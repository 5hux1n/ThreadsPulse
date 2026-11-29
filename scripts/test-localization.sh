#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
temp_dir=$(mktemp -d /tmp/tp-localization-test.XXXXXX)
trap 'rm -rf "$temp_dir"' EXIT
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-16.4.app/Contents/Developer}"
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
python3 "$root/scripts/generate-localization.py" \
    --source "$root/resources/localization" --output "$root/.generated/TPLocalizationData.h"
python3 - "$root" "$temp_dir/source-tables.plist" <<'PY'
import hashlib
from pathlib import Path
import plistlib
import re
import runpy
import subprocess
import sys

root = Path(sys.argv[1])
parse_strings = runpy.run_path(str(root / 'scripts/generate-localization.py'))['parse_strings']
assert parse_strings('/* lead */ "key" /* between */ = "value"; // end', '<test>') == {'key': 'value'}
assert parse_strings(r'"quote\" slash\\ line\n" = "Unicode \u4e2d";', '<test>') == {'quote" slash\\ line\n': 'Unicode 中'}
for invalid in (
    '"a" = "b"; garbage', '"a" = "b"; "a" = "c";',
    r'"a" = "bad\q";', '"a" = "b"', '"a" = 12;', '/* unterminated',
):
    try:
        parse_strings(invalid, '<invalid>')
    except ValueError as error:
        assert '<invalid>:' in str(error), 'Parser errors must identify the source location'
    else:
        raise AssertionError(f'Unsupported or incomplete .strings accepted: {invalid}')
expected_hashes = {
    'en': '6a383e317b4bc31f19d2c2018e8a0592c9bd6c0f6e758c2968338149ed266392',
    'ja': '925cbe8c19ab04af686f41c34c9ba614747cb5ec28a30d4bdbc7d5ef9375c33d',
    'ko': 'f2aa8fb44295d6ae20e609e4974cb4201851fa46d5232da81a9641b507b8e9c9',
    'vi': '9196cba020d9b828d5ec954467f6320c5392faf93cfd58efe2add57e82d19de8',
    'zh-Hans': '8d257da5a240c1e375d285aba7fc634cc03ad8df824dca789a6566fd6ba580fa',
    'zh-Hant': 'f20341cafae86298b0d82a8d4f9cfb5807f34d37b7e98891fc3275a7c31c71be',
}
tables = {}
for code, expected_hash in expected_hashes.items():
    source = root / 'resources/localization' / f'{code}.lproj/Localizable.strings'
    assert hashlib.sha256(source.read_bytes()).hexdigest() == expected_hash, f'{code}: source changed during migration'
    tables[code] = plistlib.loads(subprocess.check_output([
        '/usr/bin/plutil', '-convert', 'xml1', '-o', '-', str(source)
    ]))
    assert parse_strings(source.read_text(), source) == tables[code], f'{code}: Python/plutil mismatch'
header = root / '.generated/TPLocalizationData.h'
payload = bytes(int(value, 16) for value in re.findall(r'0x([0-9a-f]{2})', header.read_text()))
assert len(payload) == 154386
assert hashlib.sha256(payload).hexdigest() == '623b8c91647fa576bac289c25a9f046dca8248d930add1a60e1a53a231905496', 'Payload changed when removing plutil dependency'
catalog = plistlib.loads(payload)
assert catalog['tables'] == tables, 'Embedded tables must match every source key and value'
assert catalog['developmentRegion'] == 'en'
assert catalog['localizations'] == ['en', 'zh-Hant', 'zh-Hans', 'ja', 'ko', 'vi']
assert not list((root / 'layout').rglob('*.bundle')), 'No external localization bundle may be packaged'
before = header.stat().st_mtime_ns
subprocess.run([sys.executable, str(root / 'scripts/generate-localization.py'),
                '--source', str(root / 'resources/localization'), '--output', str(header)], check=True)
assert header.stat().st_mtime_ns == before, 'Unchanged translations must not trigger a rebuild'
Path(sys.argv[2]).write_bytes(plistlib.dumps(tables))
print(f'localization source preservation: PASS (6 x 568 entries; {len(payload)} embedded bytes)')
PY
xcrun --sdk macosx clang -fobjc-arc -fblocks -framework Foundation -I "$root" \
    "$root/TPLocalization.m" "$root/tests/localization.m" -o "$temp_dir/localization"
for pair in en:en zh-CN:zh-Hans zh-SG:zh-Hans zh-TW:zh-Hant zh-HK:zh-Hant zh-Hans:zh-Hans zh-Hant:zh-Hant ja:ja ko:ko vi:vi fr:en; do
    language=${pair%%:*}
    table=${pair#*:}
    TP_TEST_SYSTEM_TABLE="$table" "$temp_dir/localization" "$temp_dir/source-tables.plist" -AppleLanguages "(\"$language\")"
done
