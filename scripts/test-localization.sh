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
    'ar': '1a6f408c9a8fa4c848dc88e53fe90d75b91d484945619df144f2de3685e1476d',
    'en': '285d50a86ce41dc42a42fba9500d085321909487b7456693fa13bfea8d802bc4',
    'ja': '1f19a0ec1271d605cf1480d075eb3122d440390f7ef3964f4d666c401f159d97',
    'ko': '9d078ef282e4c74026ed37ae73cbbba4f7e8426598dc160751984830f53f6e47',
    'ru': '54b7e3551abec1b7bb0c0b74a3fcf03161a0f151dea79db9f5da45e63a7b74fd',
    'vi': 'e1e3b70c0fe7c42f82d5f2a78a7120968f021a07e11c9a8503b393e9b0063713',
    'zh-Hans': 'e245a53b322ceb71031f35f835f7acb16efc97934de35c3f4cf700b230664b1c',
    'zh-Hant': 'd111aa32df1bbc36e7ff8495bab4fca8c374e21be7a005a024550dfab304fb20',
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
assert len(payload) == 281971
assert hashlib.sha256(payload).hexdigest() == '8ddbb4490931f642f8560f1d01cae8e4aabfb488dc29d5622e7911d11439efad', 'Payload changed when removing plutil dependency'
catalog = plistlib.loads(payload)
assert catalog['tables'] == tables, 'Embedded tables must match every source key and value'
assert catalog['developmentRegion'] == 'en'
assert catalog['localizations'] == ['en', 'zh-Hant', 'zh-Hans', 'ja', 'ko', 'vi', 'ru', 'ar']
assert not list((root / 'layout').rglob('*.bundle')), 'No external localization bundle may be packaged'
before = header.stat().st_mtime_ns
subprocess.run([sys.executable, str(root / 'scripts/generate-localization.py'),
                '--source', str(root / 'resources/localization'), '--output', str(header)], check=True)
assert header.stat().st_mtime_ns == before, 'Unchanged translations must not trigger a rebuild'
Path(sys.argv[2]).write_bytes(plistlib.dumps(tables))
print(f'localization source preservation: PASS (8 x 639 entries; {len(payload)} embedded bytes)')
PY
xcrun --sdk macosx clang -fobjc-arc -fblocks -framework Foundation -I "$root" \
    "$root/TPLocalization.m" "$root/tests/localization.m" -o "$temp_dir/localization"
for pair in en:en zh-CN:zh-Hans zh-SG:zh-Hans zh-TW:zh-Hant zh-HK:zh-Hant zh-Hans:zh-Hans zh-Hant:zh-Hant ja:ja ko:ko vi:vi ru:ru ar:ar fr:en; do
    language=${pair%%:*}
    table=${pair#*:}
    TP_TEST_SYSTEM_TABLE="$table" "$temp_dir/localization" "$temp_dir/source-tables.plist" -AppleLanguages "(\"$language\")"
done
