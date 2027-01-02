#!/usr/bin/env bash
# Replace Qualcomm's Vulkan and OpenGL ES drivers with Mesa's (Turnip and freedreno,
# assets/onyx-mesa-drivers). Mesa's files have Qualcomm's names, so properties and
# SELinux labels stay as they are, and libraries that open a driver by name get Mesa
# as well. Files that only Qualcomm's two drivers used are left out of the ROM.
# OpenCL stays Qualcomm's, with libgsl, libadreno_* and libq3dtools_adreno.
set -euo pipefail

project_dir="${1:?usage: $0 /path/to/vendor/xiaomi/onyx}"
patches_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"

python3 - "$project_dir" "$patches_dir/assets/onyx-mesa-drivers" <<'PY'
from pathlib import Path
import hashlib, json, lzma, re, sys

root, assets = map(Path, sys.argv[1:])
manifest = json.loads((assets / 'manifest.json').read_text())
bp, mk = root / 'Android.bp', root / 'onyx-vendor.mk'
target = root / 'mesa'
changed = False


def write(path, data):
    global changed
    if path.exists() and path.read_bytes() == data:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    changed = True


drivers = {}
for name, info in manifest['files'].items():
    data = lzma.decompress((assets / f'{name}.xz').read_bytes())
    if hashlib.sha256(data).hexdigest() != info['sha256']:
        raise SystemExit(f'{name}.xz does not match manifest.json')
    drivers[f'{name}'] = data
licenses = sorted((assets / 'licenses').iterdir())

text = bp.read_text()


def find(name):
    found = list(re.finditer(r'^cc_prebuilt_library_shared \{\n    name: "%s",\n.*?^\}\n\n?' % re.escape(name),
                             text, re.M | re.S))
    if len(found) > 1:
        raise SystemExit(f'{bp}: {name} is defined {len(found)} times')
    return found[0] if found else None


def module(name, info):
    libs = ''.join(f'                "{lib}",\n' for lib in info['shared_libs'])
    return f'''cc_prebuilt_library_shared {{
    name: "{name}",
    owner: "mesa",
    licenses: ["onyx_mesa_license"],
    strip: {{
        none: true,
    }},
    target: {{
        android_arm64: {{
            srcs: [
                "mesa/{name}.so",
            ],
            shared_libs: [
{libs}            ],
        }},
    }},
    compile_multilib: "64",
    relative_install_path: "{info['directory']}",
    prefer: true,
    soc_specific: true,
}}

'''


for name, info in manifest['files'].items():
    name = name.removesuffix('.so')
    old = find(name)
    if old:
        text = text[:old.start()] + module(name, info) + text[old.end():]
    elif info['replaces']:
        raise SystemExit(f'{bp}: {name} not found, was it renamed?')
    else:
        text = text.rstrip('\n') + '\n\n' + module(name, info)

license_text = ''.join(f'        "mesa/licenses/{path.name}",\n' for path in licenses)
license_module = f'''license {{
    name: "onyx_mesa_license",
    license_kinds: [
        "SPDX-license-identifier-Apache-2.0",
        "SPDX-license-identifier-BSD",
        "SPDX-license-identifier-BSL-1.0",
        "SPDX-license-identifier-MIT",
    ],
    license_text: [
{license_text}    ],
}}
'''
text = re.sub(r'^license \{\n    name: "onyx_mesa_license",\n.*?^\}\n', '', text, flags=re.M | re.S)
text = text.rstrip('\n') + '\n\n' + license_module

packages = mk.read_text()
for name in manifest['left_out']:
    old = find(name)
    if old:
        text = text[:old.start()] + text[old.end():]
    # Another library that needs it would only fail on the phone if it is opened by name,
    # so this list has to be checked again when the vendor blobs are updated.
    if f'"{name}"' in text:
        raise SystemExit(f'{bp}: another module depends on {name}')
    packages = re.sub(r'^    %s \\\n' % re.escape(name), '', packages, flags=re.M)
if not re.search(r'^    libgallium_dri \\$', packages, re.M):
    packages, count = re.subn(r'^(    libEGL_adreno \\\n)', r'\1    libgallium_dri \\\n', packages, flags=re.M)
    if count != 1:
        raise SystemExit(f'{mk}: libEGL_adreno found {count} times')
for name in [*manifest['files'], *(f'{lib}.so' for lib in manifest['left_out'])]:
    name = name.removesuffix('.so')
    listed = len(re.findall(r'^    %s( \\)?$' % re.escape(name), packages, re.M))
    if listed != (0 if name in manifest['left_out'] else 1):
        raise SystemExit(f'{mk}: {name} is listed {listed} times')

for name, data in drivers.items():
    write(target / name, data)
for path in licenses:
    write(target / 'licenses' / path.name, path.read_bytes())
write(bp, text.encode())
write(mk, packages.encode())
print(f"   {'++' if changed else '--'} Mesa drivers ({manifest['version']})"
      f"{'' if changed else ' (already applied)'}")
PY
