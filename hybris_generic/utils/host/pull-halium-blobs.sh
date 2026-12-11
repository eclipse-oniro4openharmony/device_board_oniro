#!/bin/bash
#
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
# Licensed under the Apache License, Version 2.0 (the "License").
#
# Fetch + extract the Halium blobs the hybris_generic super image is
# built from, for either supported Volla phone.  Everything comes from
# public, SHA256-pinned upstream downloads: **no Ubuntu Touch install
# and no on-device dumping is required.**
#
#   -d x23    Volla Phone X23 (vidofnir)      Halium 12  -> halium-blobs/
#   -d ansuz  Volla Phone Plinius (ansuz)     Halium 14  -> halium-blobs/ansuz/
#   -d bluejay Google Pixel 6a (bluejay)      Halium 16  -> halium-blobs/bluejay/
#             (Google factory image + UBports CI; see pull_bluejay)
#   -d mimir  Volla Tablet (mimir)            Halium 13  -> halium-blobs/mimir/
#
# One-time, host-side.  The blobs are not checked in (Volla-licensed,
# 1.5–2.5 GB per device) but the SHA256 pins tie them to specific
# upstream releases.
#
# ---------------------------------------------------------------------
# Where the blobs come from (both devices use the same two sources)
# ---------------------------------------------------------------------
#   1. The **Volla UBports-installer bootstrap zip** (volla.tech/filedump)
#      — the stock firmware set the ubports-installer flashes before it
#      installs UT.  Its `super.img` carries the MediaTek **vendor**
#      partition (Mali EGL, Android HALs, vendor init.rc).  Used for the
#      X23's vendor; on the Plinius only its dtbo.img is still used (as a
#      build-time check, see build_kernel.sh).
#
#   2. The **UBports system-image channel** — `device-<sha>.tar.xz`
#      carries `system/var/lib/lxc/android/android-rootfs.img`, the
#      Halium Android *system* root (init, hwservicemanager, bionic,
#      the libhybris compat layers).  We rename it to
#      halium_system_a.img.  The sibling `boot-<sha>.tar.xz` carries the
#      pristine Halium boot chain, kept as a donor/restore kit.  On the
#      Plinius the channel's `firmware-<sha>.tar.xz` supplies the vendor,
#      `vendor_dlkm` + `system_dlkm` (the stock kernel-module trees) and
#      the flashable firmware set (dtbo, lk, preloader, co-processors):
#      UT OTAs update the firmware, so it is newer than the bootstrap's.
#
# Why two sources?  Because the bootstrap zip's `system_a` inside
# super.img is allocated but zero-filled: UBports' recovery flow
# populates it later by writing android-rootfs.img into it.  Verified on
# both devices (`xxd halium_system_a.img | head` — all zeros).
#
# Updating a pin: fetch the channel index, take images[-1], and update
# the DEVICE_TAR_* / BOOT_TAR_* (/ FIRMWARE_TAR_*) constants below:
#   curl -s <channel>/index.json | jq '.images[-1]'
# The bootstrap zip pin follows the ubports-installer config:
#   curl -s https://ubports.github.io/installer-configs/v2/devices/<codename>.json | jq .
#
# Dependencies: curl, unzip, tar, xz, sha256sum, python3.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LPUNPACK="$HERE/lpunpack.py"
BLOBS_ROOT="$(cd "$HERE/../.." && pwd)/halium-blobs"

DEVICE="${HYBRIS_DEVICE:-x23}"
KEEP_DOWNLOADS=1

usage() {
    cat <<'EOF'
Usage: pull-halium-blobs.sh [-d x23|ansuz|bluejay|mimir] [--clean-downloads]

Fetch the Halium blobs for a hybris_generic device from public,
SHA256-pinned upstream downloads.  No Ubuntu Touch install needed.

Options:
  -d, --device NAME     x23 | vidofnir  (default)   -> halium-blobs/
                        ansuz | plinius             -> halium-blobs/ansuz/
                        bluejay | pixel6a           -> halium-blobs/bluejay/
                        mimir | tablet              -> halium-blobs/mimir/
                                                       (env HYBRIS_DEVICE)
      --clean-downloads delete the fetched archives when done (they are
                        kept by default — re-fetching takes minutes)
  -h, --help            this text
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -d|--device)        DEVICE="${2:?-d requires a value}"; shift 2 ;;
        --device=*)         DEVICE="${1#*=}"; shift ;;
        --clean-downloads)  KEEP_DOWNLOADS=0; shift ;;
        -h|--help)          usage; exit 0 ;;
        *) echo "Error: unknown argument '$1'" >&2; usage >&2; exit 1 ;;
    esac
done

case "$DEVICE" in
    x23|vidofnir)  DEVICE=x23 ;;
    ansuz|plinius) DEVICE=ansuz ;;
    bluejay|pixel6a) DEVICE=bluejay ;;
    mimir|tablet)  DEVICE=mimir ;;
    *) echo "Error: unknown device '$DEVICE' — known: x23 (vidofnir), ansuz (plinius), bluejay (pixel6a), mimir (tablet)" >&2; exit 1 ;;
esac

# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------
need() { command -v "$1" >/dev/null || { echo "ERROR: $1 not found on \$PATH" >&2; exit 1; }; }
for t in curl unzip tar xz sha256sum python3; do need "$t"; done

# fetch URL DEST SHA256 [HUMAN_SIZE] — idempotent, verifies every time.
fetch() {
    local url="$1" dest="$2" sha="$3" size="${4:-}"
    if [[ ! -f "$dest" ]]; then
        echo "==> Downloading $(basename "$dest")${size:+ (~$size)}…"
        curl --location --fail --progress-bar --output "$dest.tmp" "$url"
        mv "$dest.tmp" "$dest"
    fi
    echo "==> Verifying $(basename "$dest") SHA256…"
    if ! echo "$sha  $dest" | sha256sum -c -; then
        echo "ERROR: $dest does not match its pin.  Delete it and re-run to" >&2
        echo "       re-fetch, or update the pin if upstream moved." >&2
        exit 1
    fi
}

# inner_super ZIP — echo the path of super.img inside the bootstrap zip
# (it has lived at the root and one level down across Volla releases).
inner_super() {
    local zip="$1" inner
    inner="$(unzip -l "$zip" | awk '$NF ~ /super\.img$/ { print $NF; exit }')"
    [[ -n "$inner" ]] || {
        echo "ERROR: super.img not found inside $zip" >&2
        unzip -l "$zip" >&2; exit 1; }
    echo "$inner"
}

# unpack_super SUPER_IMG OUTDIR NAME:DEST [NAME:DEST …]
# lpunpack.py reads Android sparse images directly, so no simg2img and
# no multi-GB raw expansion on disk.
unpack_super() {
    local super="$1" outdir="$2"; shift 2
    echo "==> Halium super partition table:"
    python3 "$LPUNPACK" "$super"
    local spec name dest
    for spec in "$@"; do
        name="${spec%%:*}"; dest="${spec#*:}"
        python3 "$LPUNPACK" --partition "$name" "$super" "$outdir"
        mv "$outdir/$name.img" "$dest"
    done
}

# ===========================================================================
# Volla Phone X23 (vidofnir) — Halium 12
# ===========================================================================
pull_x23() {
    local BLOBS="$BLOBS_ROOT"
    mkdir -p "$BLOBS"

    # Source 1 — bootstrap zip (vendor + the pristine Halium boot.img)
    local BOOTSTRAP_URL="https://volla.tech/filedump/volla-vidofnir-12.0-ubports-installer-bootstrap-v3.zip"
    local BOOTSTRAP_SHA256="da18b5498ebae0267be894fff73bfd629be73967cf33f071d571ffc3ef46ce97"
    local BOOTSTRAP_ZIP="$BLOBS/bootstrap.zip"

    # Source 2 — system-image 20.04/arm64/android9plus/stable/vidofnir_esim,
    # pinned to stable v12 (latest as of 2026-05-12).
    local DEVICE_TAR_URL="https://system-image.ubports.com/pool/device-37ea68e425f921a10982a5cbd36345dde820b239d0c3962e2ec75adea6759e17.tar.xz"
    local DEVICE_TAR_SHA256="62306fcc600d7062a9d0e65e60c381c4605fdace17945565f9b0365c4a89b788"
    local DEVICE_TAR="$BLOBS/device.tar.xz"

    # --- halium_vendor_a.img ------------------------------------------------
    if [[ ! -f "$BLOBS/halium_vendor_a.img" ]]; then
        fetch "$BOOTSTRAP_URL" "$BOOTSTRAP_ZIP" "$BOOTSTRAP_SHA256" "478 MB"

        local INNER_SUPER
        INNER_SUPER="$(inner_super "$BOOTSTRAP_ZIP")"
        echo "    inner super: $INNER_SUPER"

        local TMP_SUPER="$BLOBS/halium-super.img"
        echo "==> Extracting $INNER_SUPER…"
        unzip -p "$BOOTSTRAP_ZIP" "$INNER_SUPER" > "$TMP_SUPER"
        unpack_super "$TMP_SUPER" "$BLOBS" "vendor_a:$BLOBS/halium_vendor_a.img"
        rm -f "$TMP_SUPER"
    fi

    # --- halium_system_a.img ------------------------------------------------
    # The bootstrap zip's system_a is zero-filled; the real Halium Android
    # /system tree is the device tarball's android-rootfs.img (~506 MB ext4).
    if [[ ! -f "$BLOBS/halium_system_a.img" ]]; then
        fetch "$DEVICE_TAR_URL" "$DEVICE_TAR" "$DEVICE_TAR_SHA256" "140 MB"
        echo "==> Extracting android-rootfs.img from device tarball…"
        ( cd "$BLOBS" && tar xJf "$DEVICE_TAR" \
            system/var/lib/lxc/android/android-rootfs.img )
        mv "$BLOBS/system/var/lib/lxc/android/android-rootfs.img" \
           "$BLOBS/halium_system_a.img"
        # tar preserves the upstream build date, which can be older than a
        # derived artifact already in out/ — that defeats -nt staleness checks.
        touch "$BLOBS/halium_system_a.img"
        rm -rf "$BLOBS/system"
    fi

    # --- halium_boot_a.img --------------------------------------------------
    # build_boot_img_chainload.sh reuses the Halium ramdisk from a pristine
    # boot.img (parse-android-dynparts, dmsetup, modprobe + a kernel-matched
    # module set).  The bootstrap zip carries it next to super.img.
    if [[ ! -f "$BLOBS/halium_boot_a.img" ]]; then
        fetch "$BOOTSTRAP_URL" "$BOOTSTRAP_ZIP" "$BOOTSTRAP_SHA256" "478 MB"
        echo "==> Extracting boot.img → halium_boot_a.img…"
        unzip -p "$BOOTSTRAP_ZIP" boot.img > "$BLOBS/halium_boot_a.img.tmp"
        mv "$BLOBS/halium_boot_a.img.tmp" "$BLOBS/halium_boot_a.img"
    fi

    (( KEEP_DOWNLOADS )) || rm -f "$BOOTSTRAP_ZIP" "$DEVICE_TAR"

    echo
    echo "Halium blobs ready:"
    ls -lh "$BLOBS/halium_system_a.img" "$BLOBS/halium_vendor_a.img" "$BLOBS/halium_boot_a.img"
    echo
    echo "Next: bash device/board/oniro/hybris_generic/kernel/x23/build_super_img.sh"
    echo "      (will detect halium-blobs/ and bake halium_system_a + halium_vendor_a"
    echo "       into the super partition alongside OHOS partitions)"
}

# ===========================================================================
# Volla Phone Plinius (ansuz) — Halium 14
# ===========================================================================
# Verified 2026-08-23 against the images dumped off a UT-running Plinius
# in P1: vendor_a / vendor_dlkm_a / system_dlkm_a extracted here are
# byte-identical to the on-device dumps (which only carry extra
# whole-partition zero padding).
pull_ansuz() {
    local BLOBS="$BLOBS_ROOT/ansuz"
    local DL="$BLOBS/downloads"
    mkdir -p "$BLOBS" "$DL"

    # Source 1 — bootstrap zip (VollaOS 14 stock firmware set; newest images
    # dated 2026-08-31).  Pin follows ubports installer-configs v2
    # devices/ansuz.yml.  Since the v4 firmware bump only its dtbo.img is
    # used here: build_kernel.sh checks that the DTB still accepts it, for
    # phones bootstrapped but not yet given the v4 firmware set.
    local BOOTSTRAP_URL="https://volla.tech/filedump/volla-ansuz-14.0-ubports-installer-bootstrap-v3.zip"
    local BOOTSTRAP_SHA256="b0f05235ea8e73cda5809f68f739ec59696e13c702298b2db1f1e2c795d7cdf2"
    local BOOTSTRAP_ZIP="$DL/bootstrap.zip"

    # Source 2 — system-image 24.04-1.x/arm64/android9plus/stable/ansuz,
    # pinned to version 4 (tag 24.04-1.5; version 5 ships the same firmware).
    local DEVICE_TAR_URL="https://system-image.ubports.com/pool/device-457cb574165c2dcd9f39b2e2cd1c9856adcda3e4b8f85c6789396ada8afb31e3.tar.xz"
    local DEVICE_TAR_SHA256="faf45a65822b5ff4926b9791d60e8ee390fcd007d47ecfae696ad64a7935c065"
    local DEVICE_TAR="$DL/device.tar.xz"
    local BOOT_TAR_URL="https://system-image.ubports.com/pool/boot-637bdb7343d083e07a991ece4669ca30c93b13e4e7e18f455b594530d08c6fa4.tar.xz"
    local BOOT_TAR_SHA256="5ed5d4af48f66a888d009ba9cc47cc18d0d4fa84c57358f62e760b3b01e4aeb6"
    local BOOT_TAR="$DL/boot.tar.xz"
    # The same version's firmware tarball: the VollaOS 20260828 generation
    # (built 2026-09-07) that UT OTAs flash.  Its vendor_dlkm/system_dlkm are
    # what the port repo's 29554f8 vendor_boot modules (mtk-pogo-usb for the
    # Plinius Plus, new tcpc/charger classes) were built against: the
    # bootstrap's older vendor_dlkm rejects them (touch, sensors, camera and
    # accdet fail on symbol CRCs).  Its dtbo/lk/preloader/co-processor images
    # go to halium-blobs/ansuz/firmware/ for `flash-native.sh --firmware`.
    local FIRMWARE_TAR_URL="https://system-image.ubports.com/pool/firmware-da7620ded0f1904afa9a4fb4feabc1df81603728c464b6b13506b9e86745bc03.tar.xz"
    local FIRMWARE_TAR_SHA256="4b8902d01033891ea007267c211b02048f81d04f54978457089d7cfbe2b42ad6"
    local FIRMWARE_TAR="$DL/firmware.tar.xz"

    # --- halium_{vendor,vendor_dlkm,system_dlkm}_a.img + firmware/ ----------
    # A stamp records which firmware pin the extracted images came from, so
    # a tree that pulled an older pin re-extracts after a pin bump.
    local STAMP="$BLOBS/.firmware-sha256"
    if [[ ! -f "$BLOBS/halium_vendor_a.img" \
       || ! -f "$BLOBS/halium_vendor_dlkm_a.img" \
       || ! -f "$BLOBS/halium_system_dlkm_a.img" \
       || ! -d "$BLOBS/firmware" \
       || "$(cat "$STAMP" 2>/dev/null)" != "$FIRMWARE_TAR_SHA256" ]]; then
        fetch "$FIRMWARE_TAR_URL" "$FIRMWARE_TAR" "$FIRMWARE_TAR_SHA256" "578 MB"
        echo "==> Extracting the firmware tarball…"
        rm -rf "$DL/partitions" "$BLOBS/firmware"
        tar xJf "$FIRMWARE_TAR" -C "$DL"
        local p
        for p in vendor vendor_dlkm system_dlkm; do
            mv "$DL/partitions/$p.img" "$BLOBS/halium_${p}_a.img"
            touch "$BLOBS/halium_${p}_a.img"   # see the halium_system_a note below
        done
        mv "$DL/partitions" "$BLOBS/firmware"
        echo "$FIRMWARE_TAR_SHA256" > "$STAMP"
    fi
    if [[ ! -f "$BOOTSTRAP_ZIP" ]] && (( KEEP_DOWNLOADS )); then
        fetch "$BOOTSTRAP_URL" "$BOOTSTRAP_ZIP" "$BOOTSTRAP_SHA256" "816 MB"
    fi

    # --- halium_system_a.img ------------------------------------------------
    if [[ ! -f "$BLOBS/halium_system_a.img" ]]; then
        fetch "$DEVICE_TAR_URL" "$DEVICE_TAR" "$DEVICE_TAR_SHA256" "144 MB"
        echo "==> Extracting android-rootfs.img from device tarball…"
        ( cd "$DL" && tar xJf "$DEVICE_TAR" \
            system/var/lib/lxc/android/android-rootfs.img )
        mv "$DL/system/var/lib/lxc/android/android-rootfs.img" \
           "$BLOBS/halium_system_a.img"
        # tar preserves the upstream build date, which can be older than
        # out/hybris_generic/halium_apex.img and so defeat build_super_img.sh's
        # -nt staleness check.  Stamp it now instead.
        touch "$BLOBS/halium_system_a.img"
        rm -rf "$DL/system"
    fi

    # --- ut-boot/{boot,init_boot,vendor_boot}.img ---------------------------
    # The pristine Halium boot chain for this channel version.  Two uses:
    #   * donor fallback for kernel/ansuz/build_init_boot_chainload.sh when
    #     the kernel has not been built locally (its ramdisk is the one the
    #     chainload splices /init into, and its vendor_boot carries the DTB +
    #     ABM recovery fragment);
    #   * the UT restore kit, if you ever want the phone back on Ubuntu Touch.
    # NOTE: these are the *Halium* images, not the bootstrap zip's stock
    # VollaOS ones.  Their kernel-module set matches this channel's kernel —
    # pair them with build_kernel.sh's boot.img only if you know what you
    # are doing (build_kernel.sh emits its own matched trio).
    if [[ ! -f "$BLOBS/ut-boot/init_boot.img" \
       || "$(cat "$BLOBS/ut-boot/.sha256" 2>/dev/null)" != "$BOOT_TAR_SHA256" ]]; then
        fetch "$BOOT_TAR_URL" "$BOOT_TAR" "$BOOT_TAR_SHA256" "47 MB"
        echo "==> Extracting the pristine Halium boot chain…"
        rm -rf "$BLOBS/ut-boot"
        mkdir -p "$BLOBS/ut-boot"
        tar xJf "$BOOT_TAR" -C "$BLOBS/ut-boot" --strip-components=1 partitions/
        echo "$BOOT_TAR_SHA256" > "$BLOBS/ut-boot/.sha256"
    fi

    (( KEEP_DOWNLOADS )) || rm -rf "$DL"

    echo
    echo "Halium blobs ready:"
    ls -lh "$BLOBS"/halium_*.img "$BLOBS"/ut-boot/*.img
    echo "Firmware set for flash-native.sh --firmware: $(ls "$BLOBS/firmware" | tr '\n' ' ')"
    echo
    echo "Next: bash device/board/oniro/hybris_generic/kernel/ansuz/build_super_img.sh"
    echo "      (bakes halium_{system,vendor,vendor_dlkm,system_dlkm}_a + a"
    echo "       flattened halium_apex_a into the super partition alongside"
    echo "       the OHOS partitions)"
}

# ===========================================================================
# Google Pixel 6a (bluejay) — Halium 16 on the stock Android 17 vendor
# ===========================================================================
# The stock firmware stays on the phone: vendor_b and vendor_dlkm_b are the
# Halium vendor as they are, and vendor_boot/dtbo are never written.  What
# this pulls:
#   * the Google factory image CP2A.260705.006 (the firmware the phone
#     runs): its partition images go to halium-blobs/bluejay/factory/, as
#     the stock boot.img fastbootd needs on boot_b during bring-up, the
#     restore kit and the reference for vendor/vendor_dlkm;
#   * the UBports CI Halium 16 build (generic_arm64 halium-16.0 #144):
#     android-rootfs.img becomes halium_system_b.img, with the Ubuntu Touch
#     port's Android-side overlay baked in.
# The pins are the ones of the port repo's tools/fetch-inputs.sh
# (github.com/frankplus/google-bluejay, cloned at
# kernel/linux/google-bluejay by kernel/bluejay/build_kernel.sh); the port
# repo also supplies the overlay files.
#
# halium_system_b.img = android-rootfs.img, grown by 16 MiB (it ships with
# 32 free blocks), with:
#   /system/etc/linker.config.pb, /system/lib64/libcamera_metadata.so
#       regenerated by the port's tools/extract-stock-blobs.sh (Halium's
#       file + provideLibs, and the Android 17 library the camera HAL needs)
#   /system/etc/prop.halium              the port's
#   /halium-overlay/vendor/...           the port's vendor overlay (patched
#       vndservicemanager and its rc, the USB gadget HAL disabled, the rfkill
#       module loader, bpf.progs_loaded).  vendor_b is never written, so
#       androidd lays these over /vendor: files are bind-mounted, and
#       vendor/etc/init, which carries UT's .halium-overlay-dir marker,
#       becomes an overlayfs (androidd.c, halium_overlay()).
# Every replaced or added file gets the owner, mode and SELinux label of
# its stock counterpart.
pull_bluejay() {
    local BLOBS="$BLOBS_ROOT/bluejay"
    local DL="$BLOBS/downloads"
    local PORT
    PORT="$(cd "$HERE/../../../../../.." && pwd)/kernel/linux/google-bluejay"
    mkdir -p "$BLOBS" "$DL"
    for t in debugfs e2fsck resize2fs; do need "$t"; done

    local CI=https://ci.ubports.com/job
    local HALIUM_URL="$CI/UBportsCommunityPortsJenkinsCI/job/ubports%252Fporting%252Fcommunity-ports%252Fjenkins-ci%252Fgeneric_arm64/job/halium-16.0/144/artifact/halium_halium_arm64.tar.xz"
    local HALIUM_SHA256="d2d93e08948b7d795211b838bb99df2f7b6ff5649f28662a8c98ca7ad95f4c36"
    local HALIUM_TAR="$DL/halium_halium_arm64.tar.xz"
    local FACTORY_URL="https://dl.google.com/dl/android/aosp/bluejay-cp2a.260705.006-factory-03992adc.zip"
    local FACTORY_SHA256="03992adc723742de3fa12c6a40fb19ecbcd7f388a9eaacf93e27af466a79cb33"
    local FACTORY_ZIP="$DL/bluejay-cp2a.260705.006-factory-03992adc.zip"

    [[ -x "$PORT/tools/extract-stock-blobs.sh" ]] || {
        echo "ERROR: $PORT missing — run kernel/bluejay/build_kernel.sh first (it clones the port repo)" >&2
        exit 1; }

    fetch "$HALIUM_URL" "$HALIUM_TAR" "$HALIUM_SHA256" "140 MB"
    fetch "$FACTORY_URL" "$FACTORY_ZIP" "$FACTORY_SHA256" "3.5 GB"

    # --- factory/ ----------------------------------------------------------
    local STAMP="$BLOBS/factory/.sha256"
    if [[ "$(cat "$STAMP" 2>/dev/null)" != "$FACTORY_SHA256" ]]; then
        echo "==> Extracting the factory partition images…"
        rm -rf "$BLOBS/factory"
        mkdir -p "$BLOBS/factory"
        local inner
        inner="$(unzip -Z1 "$FACTORY_ZIP" | grep '/image-bluejay-.*\.zip$')"
        unzip -q -o "$FACTORY_ZIP" "$inner" -d "$BLOBS/factory"
        unzip -q -o "$BLOBS/factory/$inner" -d "$BLOBS/factory" \
            android-info.txt fastboot-info.txt boot.img vendor_boot.img dtbo.img \
            vendor.img vendor_dlkm.img system.img system_ext.img super_empty.img \
            vbmeta.img vbmeta_system.img vbmeta_vendor.img
        rm -rf "$BLOBS/factory/${inner%%/*}"
        ( cd "$BLOBS/factory" && sha256sum *.img > SHA256SUMS )
        echo "$FACTORY_SHA256" > "$STAMP"
    fi

    # --- the port's generated overlay files ---------------------------------
    INPUTS="$DL" "$PORT/tools/extract-stock-blobs.sh"
    local OV="$PORT/overlay/system/usr/share/halium-overlay"

    # --- halium_system_b.img ------------------------------------------------
    local OUT_IMG="$BLOBS/halium_system_b.img"
    local newest
    # AOSP's HIDL-to-AIDL radio compat service (the stock rild is HIDL
    # only, the OHOS RIL adapter speaks AIDL). Not built here: an arm64
    # Android 16 build of /vendor/bin/hw/android.hardware.radio-service.compat
    # plus the vendor libraries it needs (lib64/, 29 files), taken from the
    # vendor partition of the official LineageOS build for the Sony Xperia
    # 1 II: lineage-23.2-20261009-nightly-pdx203-signed.zip
    # (https://mirrorbits.lineageos.org/full/pdx203/20261009/). Optional:
    # without it there is no modem. RC_SHA256SUMS pins the set.
    local RC_DIR="$BLOBS/radio-compat"
    local RC_BIN="$RC_DIR/android.hardware.radio-service.compat"
    local RC_SHA256SUMS=95b371f0ebb87331aa2a92493a7ebc327374e316be4c7e1dfec68c5e9c41b409
    local rc_inputs=()
    if [[ -f "$RC_BIN" ]]; then
        if [[ "$(sha256sum < "$RC_DIR/SHA256SUMS" 2>/dev/null | cut -d' ' -f1)" != "$RC_SHA256SUMS" ]] ||
           ! ( cd "$RC_DIR" && sha256sum -c --quiet SHA256SUMS ); then
            echo "ERROR: $RC_DIR does not match the pinned radio compat files" >&2
            exit 1
        fi
        rc_inputs=("$RC_BIN" "$RC_DIR"/lib64/*.so)
    else
        echo "NOTE: no $RC_BIN: the image gets no radio compat service (no modem)." >&2
    fi
    newest="$(ls -t "$HALIUM_TAR" "$OV"/system/etc/* "$OV"/system/lib64/* \
        "$OV"/vendor/bin/* "$OV"/vendor/etc/init/* "${rc_inputs[@]}" "${BASH_SOURCE[0]}" | sed -n 1p)"
    if [[ ! -f "$OUT_IMG" || "$newest" -nt "$OUT_IMG" ]]; then
        echo "==> Building halium_system_b.img…"
        local W
        W="$(mktemp -d)"
        ( cd "$W" && tar xJf "$HALIUM_TAR" system/var/lib/lxc/android/android-rootfs.img )
        local IMG="$W/system/var/lib/lxc/android/android-rootfs.img"
        truncate -s +16M "$IMG"
        # A whole block group (128 MiB): resize2fs adds inodes per group,
        # and the compat service's 30 files need more than the image has.
        [[ ${#rc_inputs[@]} -gt 0 ]] && truncate -s +128M "$IMG"
        e2fsck -fy "$IMG" > /dev/null || [[ $? -le 1 ]]
        resize2fs "$IMG" > /dev/null

        # put SRC DIR NAME MODE UID GID LABEL
        local CMDS="$W/debugfs.cmds" n=0
        : > "$CMDS"
        put() {
            local lbl="$W/label$((n++))"
            printf '%s\0' "$7" > "$lbl"
            {
                echo "cd $2"
                echo "rm $3"
                echo "write $1 $3"
                echo "sif $3 mode 0$4"
                echo "sif $3 uid $5"
                echo "sif $3 gid $6"
                echo "ea_set -f $lbl $3 security.selinux"
            } >> "$CMDS"
        }
        # mkd PATH MODE UID GID LABEL (debugfs 1.45 mkdir ignores an absolute
        # path unless the cwd is its parent: cd there, use the base name)
        mkd() {
            local lbl="$W/label$((n++))" parent="${1%/*}" base="${1##*/}"
            printf '%s\0' "$5" > "$lbl"
            {
                echo "cd ${parent:-/}"
                echo "mkdir $base"
                echo "sif $base mode 040$2"
                echo "sif $base uid $3"
                echo "sif $base gid $4"
                echo "ea_set -f $lbl $base security.selinux"
            } >> "$CMDS"
        }
        put "$OV/system/etc/linker.config.pb" /system/etc linker.config.pb 100644 0 0 u:object_r:system_file:s0
        put "$OV/system/etc/prop.halium" /system/etc prop.halium 100644 0 0 u:object_r:system_file:s0
        put "$OV/system/lib64/libcamera_metadata.so" /system/lib64 libcamera_metadata.so 100644 0 0 u:object_r:system_lib_file:s0
        mkd /halium-overlay 755 0 0 u:object_r:system_file:s0
        mkd /halium-overlay/vendor 755 0 2000 u:object_r:vendor_file:s0
        mkd /halium-overlay/vendor/bin 751 0 2000 u:object_r:vendor_file:s0
        mkd /halium-overlay/vendor/etc 755 0 2000 u:object_r:vendor_configs_file:s0
        mkd /halium-overlay/vendor/etc/init 755 0 2000 u:object_r:vendor_configs_file:s0
        put "$OV/vendor/bin/vndservicemanager" /halium-overlay/vendor/bin vndservicemanager 100755 0 2000 u:object_r:vndservicemanager_exec:s0
        local rc
        for rc in "$OV"/vendor/etc/init/*.rc "$OV"/vendor/etc/init/.halium-overlay-dir; do
            put "$rc" /halium-overlay/vendor/etc/init "$(basename "$rc")" 100644 0 0 u:object_r:vendor_configs_file:s0
        done
        # Marker for libhybris' q linker: system libraries resolve their
        # NEEDED entries from /android/system/lib64 first (linker.cpp,
        # open_library).  The Android 17 vendor is VNDK-less, and its
        # libbinder.so defaults to /dev/vndbinder.
        : > "$W/empty"
        put "$W/empty" /halium-overlay hybris-system-first-deps 100644 0 0 u:object_r:system_file:s0
        # Stub for Android 16 libmeminfo, which aborts in its static
        # initialiser without a netbpfload.rc version header (libhybris
        # redirects /system/etc/init/netbpfload.rc here).
        mkd /halium-overlay/hybris 755 0 0 u:object_r:system_file:s0
        printf '# 0 0 36 0 0 #\n' > "$W/netbpfload.rc"
        put "$W/netbpfload.rc" /halium-overlay/hybris netbpfload.rc 100644 0 0 u:object_r:system_file:s0
        # The real SensorService. Halium's minimediaservice registers a
        # placeholder "sensorservice" without sensors (its camera code only
        # needs the name); started after it, the real one takes the name
        # over, and sensor_host's sensor VDI is its client.
        cat > "$W/oniro-sensorservice.sh" <<'EOF'
#!/system/bin/sh
# Oniro: let minimediaservice register its placeholder "sensorservice"
# first, so this one ends up holding the name.
sleep 2
exec /system/bin/sensorservice
EOF
        cat > "$W/oniro-sensorservice.rc" <<'EOF'
# Oniro: the real SensorService, after minimediaservice's placeholder
# (/halium-overlay/hybris/oniro-sensorservice.sh). Restarted with it, since
# a restarted minimediaservice registers the placeholder again.
service oniro_sensorservice /system/bin/sh /halium-overlay/hybris/oniro-sensorservice.sh
    user system
    group system input wakelock
    disabled

on property:init.svc.minimedia=running
    restart oniro_sensorservice
EOF
        put "$W/oniro-sensorservice.sh" /halium-overlay/hybris oniro-sensorservice.sh 100755 0 0 u:object_r:system_file:s0
        if [[ ${#rc_inputs[@]} -gt 0 ]]; then
            # The radio compat service, run from the overlay with its own
            # libraries (they are Android 16 vendor builds, not the stock
            # Android 17 vendor's), plus the VINTF entries for what it
            # publishes: servicemanager only lets declared instances
            # register, and the service aborts when IRadioConfig is refused.
            mkd /halium-overlay/hybris/radio-compat 755 0 0 u:object_r:system_file:s0
            mkd /halium-overlay/hybris/radio-compat/lib64 755 0 0 u:object_r:system_file:s0
            put "$RC_BIN" /halium-overlay/hybris/radio-compat android.hardware.radio-service.compat 100755 0 0 u:object_r:system_file:s0
            local lib
            for lib in "$RC_DIR"/lib64/*.so; do
                put "$lib" /halium-overlay/hybris/radio-compat/lib64 "$(basename "$lib")" 100644 0 0 u:object_r:system_file:s0
            done
            cat > "$W/oniro-radio-compat.rc" <<'EOF'
# Oniro: AOSP's HIDL-to-AIDL radio compat service, for the OHOS RIL adapter
# (AIDL radio) on top of the HIDL-only rild_exynos.
service vendor.radio-compat /halium-overlay/hybris/radio-compat/android.hardware.radio-service.compat
    class hal
    user nobody
    group system radio
    setenv LD_LIBRARY_PATH /halium-overlay/hybris/radio-compat/lib64
EOF
            put "$W/oniro-radio-compat.rc" /halium-overlay/vendor/etc/init oniro-radio-compat.rc 100644 0 0 u:object_r:vendor_configs_file:s0
            {
                echo '<manifest version="9.0" type="device">'
                echo '    <!-- Oniro: what the radio compat service publishes (two slots). -->'
                echo '    <hal format="aidl">'
                echo '        <name>android.hardware.radio.config</name>'
                echo '        <fqname>IRadioConfig/default</fqname>'
                echo '    </hal>'
                local pkg
                for pkg in data:IRadioData messaging:IRadioMessaging modem:IRadioModem \
                           network:IRadioNetwork sim:IRadioSim voice:IRadioVoice; do
                    echo '    <hal format="aidl">'
                    echo "        <name>android.hardware.radio.${pkg%%:*}</name>"
                    echo "        <fqname>${pkg#*:}/slot1</fqname>"
                    echo "        <fqname>${pkg#*:}/slot2</fqname>"
                    echo '    </hal>'
                done
                echo '</manifest>'
            } > "$W/oniro-radio-compat.xml"
            mkd /halium-overlay/vendor/etc/vintf 755 0 2000 u:object_r:vendor_configs_file:s0
            mkd /halium-overlay/vendor/etc/vintf/manifest 755 0 2000 u:object_r:vendor_configs_file:s0
            put "$W/oniro-radio-compat.xml" /halium-overlay/vendor/etc/vintf/manifest oniro-radio-compat.xml 100644 0 0 u:object_r:vendor_configs_file:s0
            # overlayfs, not bind mounts, for a new file in an existing
            # directory. The marker goes in vintf/, not vintf/manifest/:
            # libvintf parses every file of manifest/, and an empty marker
            # there voids the whole device manifest (servicemanager then
            # refuses every AIDL HAL: keymint, boot control, ...). In vintf/
            # it only opens fixed names; overlayfs merges manifest/ below.
            put "$W/empty" /halium-overlay/vendor/etc/vintf .halium-overlay-dir 100644 0 0 u:object_r:vendor_configs_file:s0
        fi
        put "$W/oniro-sensorservice.rc" /halium-overlay/vendor/etc/init oniro-sensorservice.rc 100644 0 0 u:object_r:vendor_configs_file:s0
        debugfs -w -f "$CMDS" "$IMG" > "$W/debugfs.log" 2>&1
        if grep -v -E '^debugfs[: ]|^Allocated inode|^rm: File not found|^$' "$W/debugfs.log" | grep -q .; then
            echo "ERROR: debugfs reported problems:" >&2
            grep -v -E '^debugfs[: ]|^Allocated inode|^rm: File not found|^$' "$W/debugfs.log" >&2
            rm -rf "$W"; exit 1
        fi
        e2fsck -fn "$IMG" > /dev/null || { echo "ERROR: halium_system_b.img fails e2fsck" >&2; rm -rf "$W"; exit 1; }
        mv "$IMG" "$OUT_IMG"
        rm -rf "$W"
    fi

    (( KEEP_DOWNLOADS )) || rm -rf "$DL"

    echo
    echo "Halium blobs ready:"
    ls -lh "$OUT_IMG" "$BLOBS"/factory/*.img
    echo
    echo "Next: bash device/board/oniro/hybris_generic/kernel/bluejay/build_partition_imgs.sh"
}

# ===========================================================================
# Volla Tablet (mimir) — Halium 13, MT8781 (an MT6789 / Helio G99 part)
# ===========================================================================
# The Ubuntu Touch stack, as ubports-installer + one OTA leave a tablet:
#
#   1. bootstrap zip (installer-configs v2 devices/mimir.json, the
#      "bootstrap" step): the Android 13 firmware set UT flashes to slot a
#      (preloader, tee, md1img, the co-processors, vbmeta, csci, logo).
#   2. system-image 24.04-2.x/arm64/android9plus/stable/mimir version 2
#      (tag 24.04-2.2, device=20261021, firmware=20260113):
#        device-*.tar.xz   -> android-rootfs.img (Halium 13 /system)
#        firmware-*.tar.xz -> vendor.img (TQ3A build 48), lk, pi_img — the
#                             images UT OTAs refresh over the bootstrap's
#        boot-*.tar.xz     -> the Halium boot, vendor_boot, dtbo
#
# Outputs (halium-blobs/mimir/):
#   halium_vendor_a.img   the firmware tarball's vendor (ext4).  The
#                         bootstrap's vendor_dlkm is NOT used: it holds the
#                         stock kernel's modules, ours come from vendor_boot.
#   halium_system_a.img   android-rootfs.img + the UT port's Android-side
#                         overlay (see below)
#   ut-boot/{boot,vendor_boot,dtbo}.img  the pristine Halium boot chain:
#                         chainload ramdisk donor + the UT restore kit
#   firmware/<part>.img   -> <part>_a  (flash-native.sh -d mimir --firmware)
#   firmware/unslotted/<part>.img -> <part>
#
# The overlay baked into halium_system_a.img (from the port repo
# gitlab.com/ubports/porting/reference-device-ports/halium13/volla-tablet/
# volla-mimir, overlay/system/usr/share/halium-overlay):
#   /system/etc/prop.halium  Halium init reads it as an override file (the
#       image ships it empty).  ro.hardware.egl=mali is the one that
#       matters: the vendor's "meow" MTK EGL wrapper does not load.
#   /halium-overlay/vendor/etc/init/android.hardware.neuralnetworks-shim-
#       service-mtk.rc  marks the MTK NN HAL disabled (androidd binds it
#       over the vendor's, see androidd.c halium_overlay()).
# The port's other overlay files are UT-only (PulseAudio-format audio
# policy, an SELinux-stub vndservicemanager, zram/swap tuning) and are left
# out, as on the X23.
pull_mimir() {
    local BLOBS="$BLOBS_ROOT/mimir"
    local DL="$BLOBS/downloads"
    mkdir -p "$BLOBS" "$DL"

    local BOOTSTRAP_URL="https://volla.tech/filedump/volla-mimir-13.0-ubports-installer-bootstrap.zip"
    local BOOTSTRAP_SHA256="1d3aaa0e78834e9e6667c43c79ef748737b5264c0c6641917636240484be022c"
    local BOOTSTRAP_ZIP="$DL/bootstrap.zip"
    local DEVICE_TAR_URL="https://system-image.ubports.com/pool/device-332dd370a29c939f802f4f42174cf013ffc3c365d4df5e68352f3ea08e60ada8.tar.xz"
    local DEVICE_TAR_SHA256="304b64fba488fd9c1a2430b0921208d1ee45f890d67e85cdd7b9e94ff7fbf761"
    local DEVICE_TAR="$DL/device.tar.xz"
    local BOOT_TAR_URL="https://system-image.ubports.com/pool/boot-7cb1141be4ca8a5b4335f4e559c17f119fd2eb56e6578e51edc0121a2ccfa757.tar.xz"
    local BOOT_TAR_SHA256="0d449d4e4b30d109108fa2c655f52c601fe64edb1ae965797c99d8ec8916f993"
    local BOOT_TAR="$DL/boot.tar.xz"
    local FIRMWARE_TAR_URL="https://system-image.ubports.com/pool/firmware-ed6cc4d004add5e5e6b097a00449312af348f317c442eefb2abf304798964b2f.tar.xz"
    local FIRMWARE_TAR_SHA256="2bbf05729c131abc9f95eff1f43602b2c824d3670a89ed83b65151eda824ca74"
    local FIRMWARE_TAR="$DL/firmware.tar.xz"

    # --- halium_vendor_a.img + firmware/ -------------------------------------
    local STAMP="$BLOBS/.firmware-sha256"
    local STAMP_VAL="$BOOTSTRAP_SHA256 $FIRMWARE_TAR_SHA256"
    if [[ ! -f "$BLOBS/halium_vendor_a.img" || ! -d "$BLOBS/firmware" \
       || "$(cat "$STAMP" 2>/dev/null)" != "$STAMP_VAL" ]]; then
        fetch "$FIRMWARE_TAR_URL" "$FIRMWARE_TAR" "$FIRMWARE_TAR_SHA256" "205 MB"
        fetch "$BOOTSTRAP_URL" "$BOOTSTRAP_ZIP" "$BOOTSTRAP_SHA256" "521 MB"
        echo "==> Extracting the firmware tarball…"
        rm -rf "$DL/partitions" "$BLOBS/firmware"
        tar xJf "$FIRMWARE_TAR" -C "$DL"
        mv "$DL/partitions/vendor.img" "$BLOBS/halium_vendor_a.img"
        touch "$BLOBS/halium_vendor_a.img"   # see the halium_system_a note below

        echo "==> Extracting the bootstrap firmware set…"
        mkdir -p "$BLOBS/firmware/unslotted"
        local f
        # <zip member>:<partition>, in the order the installer flashes them
        for f in preloader_tb8781p1_64.bin:preloader md1img.img:md1img \
                 spmfw.img:spmfw dpm.img:dpm scp.img:scp sspm.img:sspm \
                 mcupm.img:mcupm gz.img:gz tee.img:tee vbmeta.img:vbmeta; do
            unzip -p "$BOOTSTRAP_ZIP" "${f%%:*}" > "$BLOBS/firmware/${f##*:}.img"
        done
        unzip -p "$BOOTSTRAP_ZIP" csci.ini > "$BLOBS/firmware/unslotted/csci.img"
        unzip -p "$BOOTSTRAP_ZIP" logo.bin > "$BLOBS/firmware/unslotted/logo.img"
        # The OTA's newer lk / pi_img replace the bootstrap's.
        mv "$DL/partitions/lk.img" "$DL/partitions/pi_img.img" "$BLOBS/firmware/"
        rm -rf "$DL/partitions"

        # vbmeta: the installer flashes it with `--disable-verity`, which
        # fastboot implements by setting AVB_VBMETA_IMAGE_FLAGS_HASHTREE_DISABLED
        # (bit 0 of the big-endian flags word at offset 120).  Do it here so
        # flash-native.sh can flash every firmware image the same way.
        python3 - "$BLOBS/firmware/vbmeta.img" <<'PYEOF'
import struct, sys
p = sys.argv[1]
b = bytearray(open(p, 'rb').read())
assert b[:4] == b'AVB0', 'not an AVB vbmeta image'
flags, = struct.unpack_from('>I', b, 120)
struct.pack_into('>I', b, 120, flags | 1)
open(p, 'wb').write(b)
PYEOF
        echo "$STAMP_VAL" > "$STAMP"
    fi

    # --- ut-boot/{boot,vendor_boot,dtbo}.img ---------------------------------
    if [[ ! -f "$BLOBS/ut-boot/boot.img" \
       || "$(cat "$BLOBS/ut-boot/.sha256" 2>/dev/null)" != "$BOOT_TAR_SHA256" ]]; then
        fetch "$BOOT_TAR_URL" "$BOOT_TAR" "$BOOT_TAR_SHA256" "55 MB"
        echo "==> Extracting the pristine Halium boot chain…"
        rm -rf "$BLOBS/ut-boot"
        mkdir -p "$BLOBS/ut-boot"
        tar xJf "$BOOT_TAR" -C "$BLOBS/ut-boot" --strip-components=1 partitions/
        echo "$BOOT_TAR_SHA256" > "$BLOBS/ut-boot/.sha256"
    fi

    # --- halium_system_a.img -------------------------------------------------
    local OUT_IMG="$BLOBS/halium_system_a.img"
    if [[ ! -f "$OUT_IMG" || "${BASH_SOURCE[0]}" -nt "$OUT_IMG" ]]; then
        fetch "$DEVICE_TAR_URL" "$DEVICE_TAR" "$DEVICE_TAR_SHA256" "131 MB"
        echo "==> Building halium_system_a.img…"
        local W
        W="$(mktemp -d)"
        ( cd "$W" && tar xJf "$DEVICE_TAR" system/var/lib/lxc/android/android-rootfs.img )
        local IMG="$W/system/var/lib/lxc/android/android-rootfs.img"
        # It ships with 31 free blocks and 28 free inodes.
        truncate -s +16M "$IMG"
        e2fsck -fy "$IMG" > /dev/null || [[ $? -le 1 ]]
        resize2fs "$IMG" > /dev/null

        cat > "$W/prop.halium" <<'PROPEOF'
# Oniro: from the Ubuntu Touch volla-mimir port's prop.halium
ro.product.vendor.device=mimir
ro.product.model=Volla Tablet
ro.product.vendor.model=Volla Tablet
ro.product.vendor.manufacturer=Volla
# Mali GLES directly: the vendor's ro.hardware.egl=meow MTK wrapper fails
ro.hardware.egl=mali
PROPEOF
        cat > "$W/nn-shim.rc" <<'RCEOF'
service neuralnetworks_hal_service_shim_mtk /vendor/bin/hw/android.hardware.neuralnetworks-shim-service-mtk
    class hal
    user system
    group system
    group system readproc
    task_profiles NNApiHALPerformance
    disabled

on post-fs-data
    mkdir /data/vendor/nn 0775 system system

on post-fs-data
    mkdir /data/vendor/nn/debug_plus 0775 system system
RCEOF

        local CMDS="$W/debugfs.cmds" n=0
        : > "$CMDS"
        put() {   # put SRC DIR NAME MODE UID GID LABEL
            local lbl="$W/label$((n++))"
            printf '%s\0' "$7" > "$lbl"
            {
                echo "cd $2"
                echo "rm $3"
                echo "write $1 $3"
                echo "sif $3 mode 0$4"
                echo "sif $3 uid $5"
                echo "sif $3 gid $6"
                echo "ea_set -f $lbl $3 security.selinux"
            } >> "$CMDS"
        }
        mkd() {   # mkd PATH MODE UID GID LABEL
            local lbl="$W/label$((n++))" parent="${1%/*}" base="${1##*/}"
            printf '%s\0' "$5" > "$lbl"
            {
                echo "cd ${parent:-/}"
                echo "mkdir $base"
                echo "sif $base mode 040$2"
                echo "sif $base uid $3"
                echo "sif $base gid $4"
                echo "ea_set -f $lbl $base security.selinux"
            } >> "$CMDS"
        }
        put "$W/prop.halium" /system/etc prop.halium 100644 0 0 u:object_r:system_file:s0
        mkd /halium-overlay 755 0 0 u:object_r:system_file:s0
        mkd /halium-overlay/vendor 755 0 2000 u:object_r:vendor_file:s0
        mkd /halium-overlay/vendor/etc 755 0 2000 u:object_r:vendor_configs_file:s0
        mkd /halium-overlay/vendor/etc/init 755 0 2000 u:object_r:vendor_configs_file:s0
        put "$W/nn-shim.rc" /halium-overlay/vendor/etc/init \
            android.hardware.neuralnetworks-shim-service-mtk.rc 100644 0 0 u:object_r:vendor_configs_file:s0
        debugfs -w -f "$CMDS" "$IMG" > "$W/debugfs.log" 2>&1
        # `rm` of a not-yet-existing file reports "File not found": benign.
        if grep -v '^rm: File not found' "$W/debugfs.log" \
                | grep -qiE 'error|not found|could not'; then
            cat "$W/debugfs.log" >&2
            rm -rf "$W"
            echo "ERROR: debugfs failed while baking the overlay" >&2
            exit 1
        fi
        e2fsck -fn "$IMG" > /dev/null
        mv "$IMG" "$OUT_IMG"
        # tar preserves the upstream build date; stamp it so derived images
        # in out/ see it as new (build_super_img.sh -nt checks).
        touch "$OUT_IMG"
        rm -rf "$W"
    fi

    (( KEEP_DOWNLOADS )) || rm -rf "$DL"

    echo
    echo "Halium blobs ready:"
    ls -lh "$BLOBS"/halium_*.img "$BLOBS"/ut-boot/*.img
    echo "Firmware set for flash-native.sh -d mimir --firmware:"
    echo "  $(cd "$BLOBS/firmware" && ls *.img unslotted/*.img | tr '\n' ' ')"
    echo
    echo "Next: bash device/board/oniro/hybris_generic/kernel/mimir/build_kernel.sh"
    echo "      bash device/board/oniro/hybris_generic/kernel/mimir/build_super_img.sh"
}

case "$DEVICE" in
    x23)     pull_x23 ;;
    ansuz)   pull_ansuz ;;
    bluejay) pull_bluejay ;;
    mimir)   pull_mimir ;;
esac
