#!/usr/bin/env bash
# QPR2 system modules use android.media.audio.common.types-V6 (V5 plus one enum
# value), while the libwfdservice prebuilt still names V5. Update its Soong
# dependency and its DT_NEEDED entry together; the names have equal length.
# libaudiofoundation is vendor-only on QPR2; system modules link the _system
# module, which still installs libaudiofoundation.so.
set -euo pipefail

python3 - "${1:?usage: $0 /path/to/vendor/xiaomi/onyx}" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
blob = root / 'proprietary/system_ext/lib64/libwfdservice.so'
bp = root / 'Android.bp'
OLD, NEW = b'android.media.audio.common.types-V5-cpp', b'android.media.audio.common.types-V6-cpp'

data = blob.read_bytes()
text = bp.read_bytes()
start = text.index(b'    name: "libwfdservice",')
end = text.index(b'\n}\n', start)
module = text[start:end]
pending = []
for path, scope, suffix in ((blob, data, b'.so\0'), (bp, module, b'"')):
    old, new = scope.count(OLD + suffix), scope.count(NEW + suffix)
    if (old, new) == (0, 1):
        continue
    if (old, new) != (1, 0):
        raise SystemExit(f'{path}: unexpected audio types dependency (V5={old}, V6={new})')
    pending.append(path)
FOUNDATION = b'"libaudiofoundation",'
fixed = module.replace(OLD + b'"', NEW + b'"').replace(FOUNDATION, b'"libaudiofoundation_system",')
if b'"libaudiofoundation_system",' not in fixed:
    raise SystemExit(f'{bp}: libwfdservice no longer links libaudiofoundation')
if blob in pending:
    blob.write_bytes(data.replace(OLD + b'.so\0', NEW + b'.so\0'))
if fixed != module:
    bp.write_bytes(text[:start] + fixed + text[end:])
print('   ++ libwfdservice uses audio common types V6' if pending or fixed != module
      else '   -- libwfdservice already uses audio common types V6')
PY
