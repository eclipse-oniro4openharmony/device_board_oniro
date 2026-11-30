#!/bin/bash
#
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
# Licensed under the Apache License, Version 2.0 (the "License").
#
# Build the OHOS-patched android14-6.1-halium GKI kernel for the Google
# Pixel 6a (bluejay) with the Ubuntu Touch port repo's build flow.
#
# The port repo (github.com/frankplus/google-bluejay) pins the kernel, the
# Halium build tools and its own three kernel patches (rfkill hal_owned,
# vhci no_suspend_notifier, pm_no_vt_switch). This script puts the repo and
# the kernel tree at their pins, applies the port patches and then the OHOS
# changes shared with the Plinius (../gki-6.1/apply-ohos.sh), and runs the
# port's build.sh -k (kernel + boot.img).
#
# KMI gate: the 318 stock modules of Android 17 CP2A.260705.006
# (vendor_boot first stage + vendor_dlkm) are never rebuilt, so every CRC
# they import must match our Module.symvers. The port's tools/kmi-check.py
# checks that against kmi/stock-module-versions.tsv and the build fails on
# any missing symbol or mismatch.
#
# Outputs, in kernel/linux/google-bluejay/out-ohos/ (out-baseline/ with
# --baseline):
#   boot.img        port boot.img: our kernel + the Halium initramfs, UT
#                   cmdline (the RAM-boot test image for the KMI gate)
#   Image.lz4, Module.symvers, kernel.config
#
# usage:
#   build_kernel.sh              # OHOS build + KMI gate
#   build_kernel.sh --baseline   # unmodified port build (no OHOS changes)

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OHOS_ROOT="$(cd "$HERE/../../../../../.." && pwd)"
PORT="$OHOS_ROOT/kernel/linux/google-bluejay"

# Pins (2026-11-30). The port repo pins the build tools and the kernel
# itself (build.sh: BUILD_TOOLS_REV, KERNEL_REV); KERNEL_SHA here must
# match its KERNEL_REV.
PORT_URL="https://github.com/frankplus/google-bluejay.git"
PORT_SHA="ab6b8eae15786a37882c84117f45cdd18d748d3f"
KERNEL_SHA="7e594be704ec938b1be2db4f49cd95f72a0b6878"   # android14-6.1-halium, 6.1.145

MODE="${1:-ohos}"
case "$MODE" in
    ohos) OUT_DIR="$PORT/out-ohos" ;;
    --baseline) OUT_DIR="$PORT/out-baseline" ;;
    *) echo "usage: $0 [--baseline]" >&2; exit 1 ;;
esac

pin_checkout() {
    local repo="$1" want="$2"
    [ "$(git -C "$repo" rev-parse HEAD)" = "$want" ] && return 0
    echo "Pinning $repo to $want..."
    git -C "$repo" cat-file -e "$want^{commit}" 2>/dev/null || \
        git -C "$repo" fetch --depth 1 origin "$want" || {
            echo "ERROR: pinned $want not fetchable for $repo" >&2; exit 1; }
    git -C "$repo" checkout -q -f --detach "$want"
}

# ---------------------------------------------------------------------------
# 1. Port repo, build tools and kernel at their pins
# ---------------------------------------------------------------------------
[ -d "$PORT" ] || git clone "$PORT_URL" "$PORT"
git -C "$PORT" checkout -q -- deviceinfo
pin_checkout "$PORT" "$PORT_SHA"
grep -q "KERNEL_REV:-$KERNEL_SHA" "$PORT/build.sh" || {
    echo "ERROR: the port's build.sh pins a different kernel than $KERNEL_SHA" >&2; exit 1; }
[ -f "$PORT/overlay/system/usr/share/halium-overlay/system/lib64/libcamera_metadata.so" ] || {
    echo "ERROR: run (cd $PORT && tools/fetch-inputs.sh halium factory && tools/extract-stock-blobs.sh)" >&2
    exit 1; }

# shellcheck disable=SC1091
. "$PORT/deviceinfo"
KERNEL_SRC="$PORT/workdir/downloads/$(basename "${deviceinfo_kernel_source%.git}")"
KERNEL_OBJ="$PORT/workdir/downloads/KERNEL_OBJ"
if [ -d "$KERNEL_SRC" ]; then
    # A previous build leaves the port and OHOS changes in the tree (and the
    # OHOS files untracked): back to pristine at the pin.
    git -C "$KERNEL_SRC" clean -fdq
    git -C "$KERNEL_SRC" checkout -q -f -- .
    pin_checkout "$KERNEL_SRC" "$KERNEL_SHA"
fi
# A missing tree is cloned at KERNEL_REV by the port's build.sh, which also
# applies the port patches. For an existing tree apply them here, before
# the OHOS changes; build.sh then sees them applied and skips them.

# ---------------------------------------------------------------------------
# 2. Port patches, OHOS changes, defconfig list
# ---------------------------------------------------------------------------
restore_deviceinfo() { git -C "$PORT" checkout -q -- deviceinfo; }
trap restore_deviceinfo EXIT

if [ -d "$KERNEL_SRC" ]; then
    for p in "$PORT"/kernel-patches/*.patch; do
        git -C "$KERNEL_SRC" apply "$p"
    done
fi
if [ "$MODE" = ohos ]; then
    if [ ! -d "$KERNEL_SRC" ]; then
        ( cd "$PORT" && ./build.sh -c )   # clone only: tree + port patches
    fi
    "$HERE/../gki-6.1/apply-ohos.sh" "$KERNEL_SRC"
    sed -i 's/^deviceinfo_kernel_defconfig=.*/deviceinfo_kernel_defconfig="gki_defconfig halium.config openharmony.config"/' \
        "$PORT/deviceinfo"
fi

# ---------------------------------------------------------------------------
# 3. Build: kernel + boot.img
# ---------------------------------------------------------------------------
( cd "$PORT" && ./build.sh -k )

# ---------------------------------------------------------------------------
# 4. KMI gate and artifacts
# ---------------------------------------------------------------------------
python3 "$PORT/tools/kmi-check.py" "$KERNEL_OBJ/Module.symvers" "$PORT/kmi/stock-module-versions.tsv"

mkdir -p "$OUT_DIR"
cp "$PORT/workdir/tmp/partitions/boot.img" "$OUT_DIR/boot.img"
cp "$KERNEL_OBJ/arch/arm64/boot/Image.lz4" "$KERNEL_OBJ/Module.symvers" "$OUT_DIR/"
cp "$KERNEL_OBJ/.config" "$OUT_DIR/kernel.config"
if [ "$MODE" = ohos ] && [ -f "$PORT/out-baseline/Module.symvers" ]; then
    # Informational: exports whose CRC moved against the unmodified kernel
    # (none of them may be imported by a stock module; the gate above
    # already proved that).
    echo "CRC changes against the baseline build:"
    awk -F'\t' 'NR == FNR { base[$2] = $1; next }
                ($2 in base) && base[$2] != $1 { print "  " $2 }' \
        "$PORT/out-baseline/Module.symvers" "$OUT_DIR/Module.symvers"
fi
sha256sum "$OUT_DIR/boot.img"
echo "Build complete ($MODE): $OUT_DIR"
