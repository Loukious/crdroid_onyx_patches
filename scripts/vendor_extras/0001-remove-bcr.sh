#!/usr/bin/env bash
# The dialer records calls itself. device_xiaomi_onyx/0036 switches Basic Call Recorder off; this
# also deletes the prebuilt, which every repo sync brings back, so it can't be packaged by accident.
set -euo pipefail
[ "$(basename "$1")" = extras ] || { echo "   !! unexpected project path: $1"; exit 1; }
if [ -d "$1/bcr" ]; then
    rm -rf "$1/bcr"
    echo "   ++ removed vendor/extras/bcr"
else
    echo "   -- vendor/extras/bcr is already gone"
fi
