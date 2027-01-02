#!/usr/bin/env bash
#
# Apply the Evolution X onyx patch set to a synced tree, overlay the Global 303 + China 305 modem
# firmware blobs, and stage the Kono-Ha kernel Image that
# vendor/extra/BoardConfigKernel.mk expects.
#
# Safe to run repeatedly: each patch is reverse-checked first, so an already
# patched tree is left alone instead of failing. The two guarded userspace fixes
# also recognize upstream replacements. Other unappliable patches are errors.
#
# usage: apply.sh [<rom root>]
#        apply.sh --preflight        validate everything that does NOT need a
#                                   synced tree, then exit. Runs in ~20s and is
#                                   meant to gate a build BEFORE it is submitted
#                                   to crave's queue, where a four-minute
#                                   failure costs three hours of waiting.
#   env: KERNEL_RELEASE_TAG   konoha release to pull the Image from (default: latest)
#        SKIP_KERNEL=1        don't fetch/stage the kernel Image
#        SKIP_FIRMWARE=1      don't overlay the firmware blobs
#        SKIP_WLAN=1          don't overlay the wlan driver
#        WITH_LINK_TO_PC      apply vendor/microsoft/linktowindows integration (default: true)
#        ONYX_ORANGEFOX_ZIP   local copy of the pinned OrangeFox ZIP
#        GITHUB_TOKEN         used for the release API if the repo is private
#
#   stage_kernel also records the release tag it staged in
#   vendor/extra/kernel/onyx/.kernel-release-tag; ci/pin-konoha-symvers.sh
#   turns that into SYMVERS_URL so the wlan module builds against exactly
#   the kernel the ROM ships.
#
# ---------------------------------------------------------------------------
# A NOTE ON PIPELINES, because it has already cost one build (crave 295566, a
# four-minute failure that took three hours of queue to reach).
#
# `pipefail` makes a pipeline's status the LAST NONZERO one, and that breaks two
# ways when a pipeline is used as a condition:
#
#   1. A nonzero PRODUCER that nonetheless printed exactly what you asked for.
#      `unzip -l` exits 1 on any warning -- junk prepended to the archive, for
#      instance -- while still printing a flawless listing. `unzip -l z | grep -q
#      ' Image\.gz$'` then reads as FALSE with Image.gz plainly in the listing.
#      This reproduces 3/3 and matches build 295566's log exactly, where the
#      diagnostic branch printed a listing that clearly contained Image.gz.
#
#   2. A consumer that EXITS EARLY. `grep -q`/`head -n` return at the first
#      match, the producer then takes SIGPIPE writing the rest, and pipefail
#      surfaces the 141. Verified here with `unzip -l | head -1` -> 141. It needs
#      the producer's output to exceed the 64 KB pipe buffer, so it is a latent
#      trap rather than what fired this time (an AnyKernel3 listing is ~1 KB).
#
# Rules for this file:
#   * Never put a pipeline in a condition. Capture the output into a variable
#     first, then match with a bash builtin. `preflight` greps for reintroductions.
#   * Better still, do not decide from a text listing at all -- attempt the
#     operation and validate the result. See extract_image.
# ---------------------------------------------------------------------------
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PREFLIGHT=0
if [ "${1:-}" = "--preflight" ]; then PREFLIGHT=1; shift; fi

ROM="$(cd "${1:-$PWD}" && pwd)"

DEVICE="${DEVICE:-onyx}"
KERNEL_REPO="${KERNEL_REPO:-Loukious/konoha-kernel-gki}"
KERNEL_DEST="vendor/extra/kernel/onyx/Image"
# This branch builds the synced 6.18 source and all matching modules with Kleaf.
export KONOHA_SOURCE_BUILD="${KONOHA_SOURCE_BUILD:-1}"
export WITH_LINK_TO_PC="${WITH_LINK_TO_PC:-true}"
if [ "$KONOHA_SOURCE_BUILD" = 1 ]; then
    SKIP_KERNEL=1
    SKIP_WLAN=1
fi

_TMPS=()
cleanup() { local d; for d in ${_TMPS[@]+"${_TMPS[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT

red()  { printf '\033[31m%s\033[0m\n' "$*"; }
grn()  { printf '\033[32m%s\033[0m\n' "$*"; }
ylw()  { printf '\033[33m%s\033[0m\n' "$*"; }

# patch directory name -> project path. Explicit rather than s|_|/| so that a
# project whose path component contains an underscore can't silently break.
declare -A PROJECT=(
    [bionic]="bionic"
    [build_make]="build/make"
    [build_release]="build/release"
    [build_soong]="build/soong"
    [device_xiaomi_onyx]="device/xiaomi/onyx"
    [device_xiaomi_onyx-miuicamera]="device/xiaomi/onyx-miuicamera"
    [device_qcom_sepolicy_vndr_sm8750]="device/qcom/sepolicy_vndr/sm8750"
    [external_iw]="external/iw"
    [external_selinux]="external/selinux"
    [external_wpa_supplicant_8]="external/wpa_supplicant_8"
    [frameworks_base]="frameworks/base"
    [frameworks_libs_systemui]="frameworks/libs/systemui"
    [frameworks_native]="frameworks/native"
    [frameworks_opt_telephony]="frameworks/opt/telephony"
    [hardware_nxp_nfc]="hardware/nxp/nfc"
    [hardware_qcom-caf_sm8750_audio_primary-hal]="hardware/qcom-caf/sm8750/audio/primary-hal"
    [hardware_qcom-caf_sm8750_display_core]="hardware/qcom-caf/sm8750/display/core"
    [hardware_xiaomi]="hardware/xiaomi"
    [kernel_platform_kernel-6.18]="kernel/platform/kernel-6.18"
    [kernel_xiaomi_sm8735]="kernel/xiaomi/sm8735"
    [kernel_xiaomi_sm8735-modules]="kernel/xiaomi/sm8735-modules"
    [kernel_xiaomi_onyx-wlan]="kernel/xiaomi/onyx-wlan"
    [lineage-sdk]="lineage-sdk"
    [packages_apps_Evolver]="packages/apps/Evolver"
    [packages_apps_Dialer]="packages/apps/Dialer"
    [packages_apps_LunarisDolby]="packages/apps/LunarisDolby"
    [packages_apps_Settings]="packages/apps/Settings"
    [packages_apps_Updater]="packages/apps/Updater"
    [packages_modules_adb]="packages/modules/adb"
    [packages_modules_Bluetooth]="packages/modules/Bluetooth"
    [system_sepolicy]="system/sepolicy"
    [system_vold]="system/vold"
    [system_security]="system/security"
    [vendor_extras]="vendor/extras"
    [vendor_gms]="vendor/gms"
    [vendor_lineage]="vendor/lineage"
    [vendor_qcom_opensource_interfaces]="vendor/qcom/opensource/interfaces"
    [vendor_xiaomi_onyx]="vendor/xiaomi/onyx"
)

fail=0 applied=0 already=0

# ------------------------------------------------------------------- patching
apply_patches() {
    local pdir key proj patch n exact fix_state
    for pdir in "$HERE"/patches/*/; do
        [ -d "$pdir" ] || continue   # unexpanded glob: no patch dirs at all
        key="$(basename "$pdir")"
        proj="${PROJECT[$key]:-}"
        if [ "$KONOHA_SOURCE_BUILD" = 1 ]; then
            case "$key" in
                kernel_xiaomi_sm8735|kernel_xiaomi_sm8735-modules|kernel_xiaomi_onyx-wlan)
                    echo "== $key (legacy 6.6 patches omitted: Onyx 6.18 source recipe)"; continue ;;
            esac
        fi
        if [ -z "$proj" ]; then
            red "FATAL: no project mapping for patches/$key"; fail=1; continue
        fi
        if [ ! -d "$ROM/$proj" ]; then
            red "FATAL: $proj missing from the tree (sync incomplete?)"; fail=1; continue
        fi

        echo "== $proj"
        for patch in "$pdir"*.patch; do
            [ -e "$patch" ] || continue
            n="$(basename "$patch")"
            if [ "$KONOHA_SOURCE_BUILD" != 1 ] && [ "$key/$n" = device_xiaomi_onyx/0024-package-source-usb-wifi-firmware.patch ]; then
                echo "   -- $n (requires the Onyx 6.18 source firmware package)"; continue
            fi
            if [ "$KONOHA_SOURCE_BUILD" = 1 ] && { [ "$key/$n" = device_xiaomi_onyx/0001-vendor-extra-kernel-hook.patch ] || [ "$key/$n" = vendor_lineage/0002-kernel-source-rw-allowlist.patch ]; }; then
                echo "   -- $n (replaced by the Onyx source-build configuration)"; continue
            fi
            exact=0
            case "$key/$n" in
                bionic/0001-exempt-permissioncontroller-from-rom-hiding.patch|\
                frameworks_base/0011-trickystore-current-user-identity.patch)
                    if ! fix_state="$(python3 "$HERE/ci/upstream_fix_state.py" "$key/$n" "$ROM/$proj")"; then
                        red "   !! $n FAILED (upstream state could not be checked)"
                        fail=1
                        continue
                    fi
                    case "$fix_state" in
                        upstream|obsolete)
                            echo "   -- $n ($fix_state implementation; not needed)"
                            already=$((already+1))
                            continue
                            ;;
                        needed) exact=1 ;;
                        *) red "   !! $n FAILED (unknown fix state: $fix_state)"; fail=1; continue ;;
                    esac
                    ;;
            esac
            case "$key/$n" in
                frameworks_base/000[3-9]-*|frameworks_base/0010-*|\
                kernel_platform_kernel-6.18/0001-sandbox-feature-rom-builds.patch|\
                frameworks_base/0013-fix-wifi-data-usage-query.patch|\
                frameworks_base/0014-pool-notification-history-strings.patch|\
                frameworks_native/0001-surfaceflinger-default-unknown-sdr-yuv-to-bt709.patch|\
                frameworks_opt_telephony/0001-apply-lte-ca-override-before-state-comparison.patch|\
                device_xiaomi_onyx/0022-label-radio-customized-region-property.patch|\
                packages_apps_Settings/0002-secure-spaces-management.patch|\
                packages_apps_Settings/0004-handle-screen-lock-removal-failure.patch|\
                vendor_xiaomi_onyx/0005-add-qcc-dme-engine.patch|\
                hardware_xiaomi/0001-fix-fingerprint-cancel-completion.patch|\
                external_selinux/*|lineage-sdk/*|hardware_nxp_nfc/*|system_security/*|system_vold/*)
                    exact=1
                    ;;
            esac

            # Already applied? Then the reverse patch applies cleanly.  Use the
            # same fuzz allowance as the forward non-security path below so a
            # context-shifted patch is not applied repeatedly just because its
            # reverse probe was stricter than its forward application.
            if { [ "$exact" = 1 ] &&
                    git -C "$ROM/$proj" apply --reverse --check "$patch" >/dev/null 2>&1; } ||
                    { [ "$exact" = 0 ] &&
                    patch -d "$ROM/$proj" -p1 -R --fuzz=3 --dry-run < "$patch" >/dev/null 2>&1; }; then
                echo "   -- $n (already applied)"
                already=$((already+1))
                continue
            fi

            if [ "$exact" = 1 ]; then
                # Auth/duress/NFC, log-derived and guarded fixes need exact context. Never
                # relocate their hunks with fuzz: source drift must fail loudly.
                if git -C "$ROM/$proj" apply --check "$patch" >/dev/null 2>&1 &&
                        git -C "$ROM/$proj" apply "$patch"; then
                    grn "   ++ $n (exact)"
                    applied=$((applied+1))
                else
                    red "   !! $n FAILED (exact apply required)"
                    fail=1
                fi
                continue
            fi

            # Use patch(1) with --fuzz=3 instead of git apply.  patch(1)
            # tolerates line-number drift (reports "offset +N lines") rather
            # than failing outright, which is the #1 cause of build breakage
            # when upstream adds/removes lines above a hunk.
            local pout
            if pout="$(patch -d "$ROM/$proj" -p1 --fuzz=3 --no-backup-if-mismatch --reject-file=- < "$patch" 2>&1)"; then
                # Report any fuzz/offset so it shows in CI logs as a heads-up.
                # Captured instead of piped: see the pipeline note up top.
                local fuzz_match
                fuzz_match="$(printf '%s' "$pout" | grep -E 'offset|fuzz' || true)"
                if [ -n "$fuzz_match" ]; then
                    ylw "   ++ $n (applied with fuzz/offset)"
                else
                    grn "   ++ $n"
                fi
                applied=$((applied+1))
            else
                red "   !! $n FAILED"
                printf '%s\n' "$pout" | sed -n '1,10p' | sed 's/^/         /'
                fail=1
            fi
        done
    done
}

# -------------------------------------------------------------------- scripts
# Content-matching scripts for simple edits (line additions/removals/swaps)
# that should never break on upstream line-number drift.  Each script receives
# $ROM/$proj as $1 and is expected to be idempotent.
apply_scripts() {
    local sdir key proj script n
    for sdir in "$HERE"/scripts/*/; do
        [ -d "$sdir" ] || continue
        key="$(basename "$sdir")"
        proj="${PROJECT[$key]:-}"
        if [ "$KONOHA_SOURCE_BUILD" = 1 ]; then
            case "$key" in
                kernel_xiaomi_sm8735|kernel_xiaomi_sm8735-modules|kernel_xiaomi_onyx-wlan)
                    echo "== $key (legacy 6.6 patches omitted: Onyx 6.18 source recipe)"; continue ;;
            esac
        fi
        if [ -z "$proj" ]; then
            red "FATAL: no project mapping for scripts/$key"; fail=1; continue
        fi
        if [ ! -d "$ROM/$proj" ]; then
            red "FATAL: $proj missing from the tree (sync incomplete?)"; fail=1; continue
        fi

        echo "== $proj (scripts)"
        for script in "$sdir"*.sh; do
            [ -e "$script" ] || continue
            n="$(basename "$script")"
            if bash "$script" "$ROM/$proj"; then
                applied=$((applied+1))
            else
                red "   !! $n FAILED"
                fail=1
            fi
        done
    done
}

# ----------------------------------------------------------- Link to PC (OEM)
# Applies the scoped framework, Settings, product, and BoardConfig integration
# from vendor/microsoft/linktowindows (synced by .repo/local_manifests/onyx.xml).
# Idempotent: integration.py checks after_sha256 and reverse-applies before
# modifying any file, and fails loudly if upstream drift breaks a hunk.
apply_link_to_pc() {
    if [ "${WITH_LINK_TO_PC:-true}" != "true" ]; then
        ylw "== Link to PC integration skipped (WITH_LINK_TO_PC=$WITH_LINK_TO_PC)"
        return 0
    fi
    local tool="$ROM/vendor/microsoft/linktowindows/tools/integration.py"
    if [ ! -f "$tool" ]; then
        red "FATAL: $tool missing -- is vendor/microsoft/linktowindows in the local manifest?"
        fail=1
        return 1
    fi
    echo "== Link to PC integration (vendor/microsoft/linktowindows)"
    if python3 "$tool" apply --allow-revision-mismatch \
            --source-root "$ROM" \
            --groups framework,settings,onyx-product,onyx-device; then
        grn "   ++ Link to PC integration OK"
    else
        red "   !! Link to PC integration FAILED"
        fail=1
        return 1
    fi
}

# ------------------------------------------------------------- firmware overlay
# vendor/xiaomi/onyx is synced from crDroid's upstream GitLab (4GB, hosted for
# free by them). Only the ~350MB that actually differs -- the Global 303 radio with the China 305 modem pair
# images and the two LHDC byte-patched blobs -- lives in our own project, and
# gets copied over the top here. A `repo sync --force-sync` reverts these; that
# is fine, apply.sh runs after every sync.
overlay_firmware() {
    local src="$ROM/vendor/xiaomi/onyx-firmware"
    local dst="$ROM/vendor/xiaomi/onyx"
    [ -d "$src" ] || { red "FATAL: $src missing -- is onyx-firmware in the local manifest?"; return 1; }
    [ -d "$dst" ] || { red "FATAL: $dst missing (sync incomplete?)"; return 1; }

    # The overlay used to split the two >100MB images into .partNN files to
    # stay under GitHub's plain-blob limit. On GitLab they are whole LFS
    # objects, so this is a straight copy. Every file with a .sha256 sibling
    # is verified against it first -- which also catches an unfetched LFS
    # pointer sneaking in as a few hundred bytes of text.
    local f want have n=0
    while IFS= read -r -d '' f; do
        f="${f#./}"
        if [ -f "$src/$f.sha256" ]; then
            want="$(cat "$src/$f.sha256")"
            have="$(sha256sum "$src/$f" | cut -d' ' -f1)"
            if [ "$have" != "$want" ]; then
                red "FATAL: $f hashes to $have, recorded digest is $want (bad LFS fetch?)"
                return 1
            fi
        fi
        cmp -s "$src/$f" "$dst/$f" && continue
        mkdir -p "$dst/$(dirname "$f")"
        cp -f "$src/$f" "$dst/$f" || { red "FATAL: cp failed for $f"; return 1; }
        n=$((n+1))
        if [ -f "$src/$f.sha256" ]; then
            grn "   ++ $f ($(stat -c%s "$src/$f") bytes, sha256 ok)"
        else
            echo "   ++ $f"
        fi
    done < <(cd "$src" && find . -type f \
                ! -path './.git/*' \
                ! -name '*.sha256' \
                ! -name 'README.md' ! -name '.gitattributes' \
                ! -name '.lfsconfig' -print0)
    echo "   ($n file(s) copied)"
}

# ------------------------------------------------------------------ wlan driver
# The tree's wlan driver (kernel/xiaomi/sm8735-modules/qcom/opensource/wlan) is
# stock MiCode. The one we actually ship is the fork at kernel/xiaomi/onyx-wlan
# (MiCode + annibale-to-onyx port + monitor mode and direct packet injection),
# synced by the local manifest. Same repo layout, but drifted enough that a git
# patch would be enormous -- so, like the firmware, it is an rsync overlay.
# BoardConfig.mk builds qcom/opensource/wlan/{platform,qcacld-3.0} as external
# kernel modules; qcacld-3.0's Kbuild reaches into ../qca-wifi-host-cmn and
# ../fw-api, so all four dirs go over together. qcacld-3.0's wrapper Makefile
# builds the module against the konoha ABI kernel (kernel/xiaomi/konoha-abi,
# prepared on demand by konoha-abi-prep.sh) instead of the tree kernel -- a
# tree-kernel module fails its driver probe on the Kono-Ha GKI kernel the ROM
# ships. A repo sync reverts this; apply.sh runs after every sync, so that is
# fine.
# qcacld-3.0 builds in-source against the konoha ABI kernel (see
# qcacld-3.0/konoha-abi-prep.sh and the wrapper Makefile there), so its build
# artifacts live next to the sources in the tree copy. Keep rsync --delete
# from wiping them on every re-apply -- the fork carries none of these files,
# so excluding them never masks a real source change.
wlan_artifact_excludes=(
    --exclude='*.o' --exclude='.*.cmd' --exclude='*.o.d'
    --exclude='*.ko' --exclude='*.mod' --exclude='*.mod.c'
    --exclude='*.symtypes' --exclude='*.symversions'
    --exclude='Module.symvers' --exclude='modules.order'
    --exclude='.konoha-abi-release'
)

overlay_wlan() {
    local src="$ROM/kernel/xiaomi/onyx-wlan"
    local dst="$ROM/kernel/xiaomi/sm8735-modules/qcom/opensource/wlan"
    [ -d "$src/qcacld-3.0" ] || { red "FATAL: $src missing -- is onyx-wlan in the local manifest?"; return 1; }
    [ -d "$dst" ] || { red "FATAL: $dst missing (sync incomplete?)"; return 1; }

    local d n=0
    for d in fw-api platform qca-wifi-host-cmn qcacld-3.0; do
        if rsync -a --delete --itemize-changes "${wlan_artifact_excludes[@]}" "$src/$d/" "$dst/$d/" > /tmp/.wlan-rsync.$$ 2>/dev/null; then
            n=$(wc -l < /tmp/.wlan-rsync.$$)
            rm -f /tmp/.wlan-rsync.$$
            if [ "$n" -gt 0 ]; then
                echo "   ++ $d ($n file(s) updated)"
            else
                echo "   -- $d (already current)"
            fi
        else
            rm -f /tmp/.wlan-rsync.$$
            red "FATAL: rsync failed for $d"
            return 1
        fi
    done
}

# ---------------------------------------------------------------- kernel Image
# zip_names <zipfile> -- newline-separated member names, empty on failure.
# `unzip -Z1` is one name per line and needs no parsing. The fallback exists
# because -Z is absent from a few stripped unzip builds; awk is used rather than
# grep|head because awk reads to EOF and so cannot lose a SIGPIPE race.
zip_names() {
    local out
    if out="$(unzip -Z1 "$1" 2>/dev/null)" && [ -n "$out" ]; then
        printf '%s' "$out"; return 0
    fi
    out="$(unzip -l "$1" 2>/dev/null \
           | awk 'NR>3 && NF>=4 { sub(/^ *[0-9]+ +[0-9-]+ +[0-9:]+ +/, ""); print }')"
    printf '%s' "$out"
}

# image_ok <file> -- true if <file> is a plausible raw arm64 kernel Image.
# An arm64 Image carries the magic 'ARM\x64' at offset 0x38.
image_ok() {
    local f="$1" sz mg
    sz="$(stat -c%s "$f" 2>/dev/null || echo 0)"
    [ "$sz" -ge 8000000 ] || return 1
    mg="$(dd if="$f" bs=1 skip=56 count=4 2>/dev/null | tr -d '\0')"
    [ "$mg" = "ARM" ] || [ "$mg" = "ARMd" ]
}

# extract_image <zip> <scratch> -- try each candidate member in turn and judge by
# the BYTES THAT COME OUT. Prints the member that worked.
#
# This deliberately does not parse `unzip -l`, which is what took build 295566
# down. Deciding from a listing makes the outcome depend on three things that
# have nothing to do with whether the member is present:
#   * the producer's exit status -- `unzip -l` exits 1 on any warning (e.g. junk
#     prepended to the archive) while still printing a flawless listing, and
#     pipefail turns that into a false condition. Reproduced 3/3, and it matches
#     the failed build's log exactly: the else branch printed a listing that
#     plainly contained Image.gz.
#   * the consumer not exiting early -- `grep -q` returning at the first match
#     SIGPIPEs the producer, and pipefail surfaces the 141.
#   * the listing's column layout, which varies between unzip builds.
# Extraction depends on none of them, and it additionally catches a member that
# exists but decompresses to garbage -- which no listing check can see.
extract_image() {
    local zip="$1" out="$2" cand
    for cand in Image.gz Image.lz4 Image; do
        case "$cand" in
            Image.gz)
                command -v gunzip >/dev/null 2>&1 || continue
                unzip -p "$zip" Image.gz  2>/dev/null | gunzip    > "$out" 2>/dev/null ;;
            Image.lz4)
                command -v lz4 >/dev/null 2>&1 || continue
                unzip -p "$zip" Image.lz4 2>/dev/null | lz4 -d -c > "$out" 2>/dev/null ;;
            Image)
                unzip -p "$zip" Image     2>/dev/null             > "$out" ;;
        esac
        # Status is ignored on purpose: a missing member makes unzip exit 11 and
        # write nothing, which image_ok rejects anyway.
        if image_ok "$out"; then printf '%s' "$cand"; return 0; fi
    done
    return 1
}

# resolve_kernel_asset <release-json> -- the wanted asset URL, or empty.
# Wants the KernelSU-Next root build WITHOUT charging bypass. The filtering is
# done in bash rather than with `... | head -1` so no producer can be SIGPIPEd.
resolve_kernel_asset() {
    local urls line lower
    urls="$(printf '%s' "$1" \
            | grep -o '"browser_download_url": *"[^"]*\.zip"' \
            | sed 's/.*"\(https[^"]*\)"/\1/')"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        lower="${line,,}"
        case "$lower" in *kernelsu-next*) ;; *) continue ;; esac
        case "$lower" in *bypasscharging*) continue ;; esac
        printf '%s' "$line"; return 0
    done <<< "$urls"
    return 1
}

# stage_kernel <dest-file> -- fetch the release asset and write a raw arm64
# Image to <dest-file>.
stage_kernel() {
    local dest="$1"
    command -v unzip >/dev/null || { red "FATAL: unzip not found"; return 1; }

    local api="https://api.github.com/repos/$KERNEL_REPO/releases"
    local auth=()
    [ -n "${GITHUB_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")

    local url
    if [ -n "${KERNEL_RELEASE_TAG:-}" ]; then
        url="$api/tags/$KERNEL_RELEASE_TAG"
    else
        url="$api/latest"
    fi

    local json code
    if ! json="$(curl -fsSL "${auth[@]+"${auth[@]}"}" -H 'Accept: application/vnd.github+json' "$url")"; then
        # Name the HTTP status, because the devspace calls this unauthenticated
        # from a shared egress IP and a rate limit looks nothing like a missing
        # release unless the code is printed.
        code="$(curl -s -o /dev/null -w '%{http_code}' "${auth[@]+"${auth[@]}"}" "$url" 2>/dev/null || echo '???')"
        red "FATAL: cannot read $url (HTTP $code)"
        case "$code" in
            403|429) ylw "       that is the GitHub API rate limit for unauthenticated calls; set GITHUB_TOKEN." ;;
            404)     ylw "       no such release. Check KERNEL_RELEASE_TAG='${KERNEL_RELEASE_TAG:-}'." ;;
        esac
        return 1
    fi

    local asset
    if ! asset="$(resolve_kernel_asset "$json")" || [ -z "$asset" ]; then
        red "FATAL: no non-bypasscharging KernelSU-Next zip in that release."
        ylw "       assets present:"
        local all
        all="$(printf '%s' "$json" | grep -o '"name": *"[^"]*\.zip"')"
        printf '%s\n' "$all" | sed 's/^/         /'
        return 1
    fi

    # The release tag, recorded next to the staged Image so the build recipes
    # can pin the wlan module's Module.symvers to this exact kernel (see
    # ci/pin-konoha-symvers.sh). Parsed with a bash regex rather than a
    # grep/head pipeline so nothing here can be SIGPIPEd under pipefail.
    local ktag=''
    [[ "$json" =~ \"tag_name\":\ *\"([^\"]+)\" ]] && ktag="${BASH_REMATCH[1]}"

    # Reject missing ABI assets in preflight, before spending queue time.
    case "$json" in
        *'"name": "Module.symvers"'*|*'"name":"Module.symvers"'*) ;;
        *) red "FATAL: release has no matching Module.symvers"; return 1 ;;
    esac
    case "$json" in
        *'"name": "Module.symvers.sha256"'*|*'"name":"Module.symvers.sha256"'*) ;;
        *) red "FATAL: release has no Module.symvers.sha256"; return 1 ;;
    esac
    [ -n "$ktag" ] || { red "FATAL: release has no tag"; return 1; }
    local digest
    digest="$(printf '%s' "$json" | python3 -c 'import json,sys; r=json.load(sys.stdin); print(next((a.get("digest") or "" for a in r["assets"] if a["browser_download_url"] == sys.argv[1]), ""))' "$asset")" \
        || { red "FATAL: cannot read release asset digest"; return 1; }
    [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] \
        || { red "FATAL: kernel asset has no SHA256 digest"; return 1; }

    ylw "   fetching $(basename "$asset")"
    local tmp; tmp="$(mktemp -d)"; _TMPS+=("$tmp")
    curl -fsSL "${auth[@]+"${auth[@]}"}" -o "$tmp/ak3.zip" "$asset" \
        || { red "FATAL: download failed"; return 1; }
    printf '%s  %s\n' "${digest#sha256:}" "$tmp/ak3.zip" | sha256sum -c - \
        || { red "FATAL: kernel asset checksum mismatch"; return 1; }

    mkdir -p "$(dirname "$dest")"

    # Extract and validate in one step; see extract_image above for why this
    # does not look at a listing. The Image lands in scratch and is only moved
    # into place once it has passed, so a failure here cannot replace a
    # previously good staged Image with a stub.
    local src
    if ! src="$(extract_image "$tmp/ak3.zip" "$tmp/Image")"; then
        red "FATAL: no usable kernel Image could be extracted from the zip."
        ylw "       zip:   $(stat -c%s "$tmp/ak3.zip" 2>/dev/null) bytes, sha256 $(sha256sum "$tmp/ak3.zip" 2>/dev/null | cut -c1-16)"
        ylw "       unzip: $(unzip -v 2>/dev/null | head -1)"
        ylw "       tools: gunzip=$(command -v gunzip || echo MISSING) lz4=$(command -v lz4 || echo MISSING)"
        ylw "       members (diagnostic only -- not used for the decision):"
        printf '%s\n' "$(zip_names "$tmp/ak3.zip")" | sed 's/^/         /'
        return 1
    fi

    mv -f "$tmp/Image" "$dest" || { red "FATAL: cannot write $dest"; return 1; }
    local sz; sz="$(stat -c%s "$dest")"
    grn "   ++ $dest ($sz bytes, from $src, arm64 magic ok)"
    if [ -n "$ktag" ]; then
        printf '%s\n' "$ktag" > "$(dirname "$dest")/.kernel-release-tag" \
            || { red "FATAL: could not record kernel release tag"; return 1; }
        grn "   ++ kernel release tag: $ktag"
    fi
}

# -------------------------------------------------------------------- preflight
# Everything checkable without a synced tree. The point is speed: crave's queue
# runs to hours, so a defect that only shows up on the build server costs a whole
# afternoon. Run this before submitting, and locally before pushing.
preflight() {
    local rc=0

    echo "== preflight 1/6: apply.sh parses"
    if bash -n "${BASH_SOURCE[0]}"; then grn "   ok"; else red "   !! syntax error"; rc=1; fi

    echo "== preflight 2/6: no early-exiting pipeline sits in a condition"
    # The bug that killed 295566. `grep -q`/`head` as the consumer of a pipeline
    # inside if/elif/while returns 141 under pipefail when the producer is still
    # writing. Catch a reintroduction here rather than on a build server.
    local offenders
    offenders="$(grep -nE '^[[:space:]]*(if|elif|while)[[:space:]].*\|[[:space:]]*(grep -q|head |head -|grep -m)' \
                 "${BASH_SOURCE[0]}" || true)"
    if [ -n "$offenders" ]; then
        red "   !! early-exiting pipeline used as a condition:"
        printf '%s\n' "$offenders" | sed 's/^/      /'
        rc=1
    else
        grn "   ok"
    fi

    echo "== preflight 3/6: patch set is structurally sound"
    local pdir key p n dirs=0 pats=0
    for pdir in "$HERE"/patches/*/; do
        [ -d "$pdir" ] || continue
        dirs=$((dirs+1))
        key="$(basename "$pdir")"
        if [ -z "${PROJECT[$key]:-}" ]; then
            red "   !! patches/$key has no PROJECT mapping (build would abort)"; rc=1
        fi
        local found=0
        for p in "$pdir"*.patch; do
            [ -e "$p" ] || continue
            found=1; pats=$((pats+1))
            if [ ! -s "$p" ]; then
                red "   !! $key/$(basename "$p") is empty"; rc=1; continue
            fi
            # --numstat parses the patch and reports what it would touch without
            # reading or writing the work tree, so it validates the file itself.
            if ! git apply --numstat "$p" >/dev/null 2>&1; then
                red "   !! $key/$(basename "$p") is not a well-formed diff"; rc=1
            fi
        done
        [ "$found" = 1 ] || { red "   !! patches/$key contains no .patch files"; rc=1; }
    done
    if [ "$dirs" = 0 ] && [ ! -d "$HERE/scripts" ]; then red "   !! no patch directories or scripts at all"; rc=1; fi
    echo "   $pats patch file(s) across $dirs project dir(s)"

    echo "== preflight 4/6: scripts are valid"
    local sdir s scripts=0 sdirs=0
    for sdir in "$HERE"/scripts/*/; do
        [ -d "$sdir" ] || continue
        sdirs=$((sdirs+1))
        key="$(basename "$sdir")"
        if [ -z "${PROJECT[$key]:-}" ]; then
            red "   !! scripts/$key has no PROJECT mapping (build would abort)"; rc=1
        fi
        for s in "$sdir"*.sh; do
            [ -e "$s" ] || continue
            scripts=$((scripts+1))
            if [ ! -s "$s" ]; then
                red "   !! $key/$(basename "$s") is empty"; rc=1; continue
            fi
            if ! bash -n "$s" 2>/dev/null; then
                red "   !! $key/$(basename "$s") has syntax errors"; rc=1
            fi
        done
    done
    echo "   $scripts script(s) across $sdirs project dir(s)"

    echo "== preflight 5/6: upstream fix guards"
    if ! python3 -B -m unittest discover -s "$HERE/ci/tests" -p test_upstream_fixes.py; then
        red "   !! upstream fix guard tests failed"; rc=1
    fi

    echo "== preflight 6/6: kernel asset resolves AND an Image really comes out"
    if [ "${SKIP_KERNEL:-0}" = "1" ]; then
        ylw "   skipped (SKIP_KERNEL=1)"
    else
        local ktmp; ktmp="$(mktemp -d)"; _TMPS+=("$ktmp")
        if stage_kernel "$ktmp/Image"; then grn "   ok"; else red "   !! kernel staging would fail the build"; rc=1; fi
    fi

    echo
    if [ "$rc" -ne 0 ]; then
        red "PREFLIGHT FAILED - do not submit a build"
    else
        grn "preflight OK - safe to submit"
    fi
    return "$rc"
}

# ------------------------------------------------------------------- dispatch
if [ "$PREFLIGHT" = 1 ]; then
    preflight
    exit $?
fi

[ -d "$ROM/.repo" ] || { red "FATAL: $ROM is not a repo tree (no .repo)"; exit 1; }
if [ "$KONOHA_SOURCE_BUILD" = 1 ]; then
    [ -f "$ROM/kernel/platform/kernel-6.18/port/rom/build.py" ] || { red "FATAL: sync the Onyx kernel source project first"; exit 1; }
fi

if [ "${SKIP_PATCHES:-0}" != "1" ]; then apply_patches; fi
apply_scripts
apply_link_to_pc

echo "== validating patched XML"
xml_projects=()
for key in "${!PROJECT[@]}"; do
    if { [ -d "$HERE/patches/$key" ] || [ -d "$HERE/scripts/$key" ]; } &&
            [ -d "$ROM/${PROJECT[$key]}" ]; then
        xml_projects+=("$ROM/${PROJECT[$key]}")
    fi
done
python3 "$HERE/ci/check-patched-xml.py" "${xml_projects[@]}" || fail=1
if [ "$fail" -ne 0 ]; then
    red "PATCHING FAILED - not safe to build"
    exit 1
fi

if [ "${SKIP_FIRMWARE:-0}" != "1" ]; then
    echo "== firmware overlay"
    if overlay_firmware; then
        echo "== refresh staged radio SHA1s"
        python3 "$HERE/ci/refresh-radio-sha1s.py" "$ROM/vendor/xiaomi/onyx" || fail=1
    else
        fail=1
    fi
fi

if [ "${SKIP_WLAN:-0}" != "1" ]; then
    echo "== wlan driver overlay"
    overlay_wlan || fail=1
fi

if [ "${SKIP_KERNEL:-0}" != "1" ]; then
    echo "== kernel"
    stage_kernel "$ROM/$KERNEL_DEST" || fail=1
fi

echo
echo "applied=$applied already-applied=$already"
if [ "$fail" -ne 0 ]; then
    red "PATCHING FAILED - not safe to build"
    exit 1
fi
grn "patch set OK"
