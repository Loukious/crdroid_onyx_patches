#!/usr/bin/env bash
# Rebuilds Pixel Launcher with more options in the Recents app menu. It always starts from the
# launcher that Evolution X ships in this checkout, so a newer one is picked up by itself. The
# builder stops when it cannot be patched safely.
set -euo pipefail

project_dir="${1:?usage: 0003-add-recents-menu-options.sh /path/to/vendor/gms}"
patches_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
helper_dir="$patches_dir/tools/onyx-launcher-recents"
work_dir="$helper_dir/.work"
launcher=system_ext/packages/privileged_apps/NexusLauncherRelease/NexusLauncherRelease.apk
allowlist=system_ext/blobs/etc/permissions/privapp-permissions-google-se.xml
stamp="$work_dir/applied-inputs.txt"
mkdir -p "$work_dir"

# A privileged app without its allowlist entries keeps the phone from starting.
python3 - "$project_dir/$allowlist" <<'PY'
import sys
import xml.etree.ElementTree as ET
granted = {p.get('name') for app in ET.parse(sys.argv[1]).getroot().iter('privapp-permissions')
           if app.get('package') == 'com.google.android.apps.nexuslauncher' for p in app.iter('permission')}
missing = {'android.permission.FORCE_STOP_PACKAGES', 'com.libremobileos.permission.START_FREEFORM'} - granted
if missing:
    sys.exit(f'Apply the vendor_gms launcher permission patch first. Missing: {sorted(missing)}')
PY

original="$work_dir/original.apk"
git -C "$project_dir" show "HEAD:$launcher" > "$original.next"
if head -c 40 "$original.next" | grep -q '^version https://git-lfs'; then
    git -C "$project_dir" lfs smudge < "$original.next" > "$original.lfs"
    mv -- "$original.lfs" "$original.next"
fi
mv -- "$original.next" "$original"

fingerprint="$( (cat "$original" "$helper_dir/build-rom.py"; find "$helper_dir/src" "$helper_dir/stubs" -name '*.java' -print0 | sort -z | xargs -0 cat) | sha256sum)"
fingerprint="${fingerprint%% *}"
current="$(sha256sum "$project_dir/$launcher")"
current="${current%% *}"
if [[ -f "$stamp" && "$(cat "$stamp")" = "$fingerprint $current" ]]; then
    printf 'The Recents menu options are already applied.\n'
    exit 0
fi
python3 "$helper_dir/build-rom.py" "$original" "$work_dir/launcher.apk"
output="$(sha256sum "$work_dir/launcher.apk")"
output="${output%% *}"
install -m 644 "$work_dir/launcher.apk" "$project_dir/$launcher.next"
mv -- "$project_dir/$launcher.next" "$project_dir/$launcher"
printf '%s %s' "$fingerprint" "$output" > "$stamp"
printf 'Installed Pixel Launcher with the Recents menu options: %s\n' "$output"
