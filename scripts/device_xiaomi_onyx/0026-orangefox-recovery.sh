#!/usr/bin/env bash
# Stage the tested Onyx OrangeFox ramdisk before the Android build starts.
set -euo pipefail

python3 - "$1" <<'PY'
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

release_url = (
    "https://github.com/Loukious/device_xiaomi_onyx-OFRP/releases/download/"
    "OFOX-2026-12-13-onyx/OrangeFox-R12.0_1-Unofficial-onyx.zip"
)
zip_sha256 = "c2e29c1a3878edf3841ca7a553e7ea7a7a4d26f1eee72381b6ec2274211e754c"
ramdisk_sha256 = "f8c788b12f2696c41332622d7bdcb8724cf2415d22a977f9d168dd29bb30f2f9"

device = Path(sys.argv[1]).resolve()
unpack = device.parents[2] / "system/tools/mkbootimg/unpack_bootimg.py"
output = device / "recovery/orangefox.cpio.lz4"


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


if output.is_file() and sha256(output) == ramdisk_sha256:
    print("   ok OrangeFox R12.0_1 ramdisk is already staged")
    sys.exit(0)

output.parent.mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(prefix=".orangefox-", dir=output.parent) as tempdir:
    temp = Path(tempdir)
    local_zip = os.environ.get("ONYX_ORANGEFOX_ZIP")
    archive = Path(local_zip) if local_zip else temp / "OrangeFox.zip"
    if not local_zip:
        subprocess.run(["curl", "--fail", "--location", "--silent", "--show-error",
                        "--retry", "3", "--output", archive, release_url], check=True)
    if sha256(archive) != zip_sha256:
        sys.exit(f"OrangeFox release checksum mismatch: {archive}")

    image = temp / "recovery.img"
    with zipfile.ZipFile(archive) as bundle, bundle.open("recovery.img") as source, image.open("wb") as target:
        shutil.copyfileobj(source, target)
    subprocess.run([sys.executable, unpack, "--boot_img", image, "--out", temp], check=True)
    ramdisk = temp / "ramdisk"
    if (temp / "kernel").stat().st_size or sha256(ramdisk) != ramdisk_sha256:
        sys.exit("OrangeFox recovery does not contain the expected Onyx ramdisk")
    ramdisk.replace(output)

print("   ++ Staged OrangeFox R12.0_1 for Onyx recovery")
PY
