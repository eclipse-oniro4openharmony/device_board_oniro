#!/bin/bash
#
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
# Licensed under the Apache License, Version 2.0 (the "License").
#
# Build the logical partition images for the Google Pixel 6a (bluejay) and
# check that they fit in the slot b group of `super`.
#
# The Volla phones get one lpmake'd super.img. The Pixel keeps the stock
# vendor_b and vendor_dlkm_b in super, so its partitions are flashed one by
# one in fastbootd (utils/host/flash-native.sh -d bluejay), which also
# sizes each partition to its image. This script writes sparse images and a
# manifest the flash script reads:
#
#   out/hybris_generic/bluejay/partitions/<name>.img   (Android sparse)
#   out/hybris_generic/bluejay/partitions/manifest     "<name> <raw bytes> <file>"
#
#   ohos_system_b    OHOS system.img     (vendor_b is the stock vendor, so
#   ohos_vendor_b    OHOS vendor.img      the OHOS ones get an ohos_ prefix)
#   sys_prod_b       OHOS sys_prod.img
#   chip_prod_b      OHOS chip_prod.img
#   halium_system_b  halium-blobs/bluejay/halium_system_b.img
#                    (utils/host/pull-halium-blobs.sh -d bluejay)
#   halium_apex_b    flattened runtime, i18n and vndk.v34 APEX payloads for
#                    the OHOS-side libhybris, mounted at /apex
#
# Budget: the group google_dynamic_partitions_b may hold 8132 MiB and
# super is 8136 MiB. The stock vendor_b (629.7 MiB) and vendor_dlkm_b
# (51.2 MiB) stay; Ubuntu Touch's system_b (4500 MiB) is deleted by the
# flash script (plan decision D2). Slot a holds nothing in the current
# metadata (read off the phone on 2026-11-30).
#
# usage: build_partition_imgs.sh

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OHOS_ROOT="$(cd "$HERE/../../../../../.." && pwd)"
IMAGES="$OHOS_ROOT/out/hybris_generic/packages/phone/images"
BLOBS="$OHOS_ROOT/device/board/oniro/hybris_generic/halium-blobs/bluejay"
OUT="$OHOS_ROOT/out/hybris_generic/bluejay/partitions"
IMG2SIMG="$OHOS_ROOT/kernel/linux/google-bluejay/workdir/downloads/kernel-build-tools/linux-x86/bin/img2simg"
command -v "$IMG2SIMG" > /dev/null || IMG2SIMG=img2simg

SUPER_SIZE=8531214336          # 8136 MiB
GROUP_MAX=8527020032           # google_dynamic_partitions_b, 8132 MiB
STOCK_KEEP=$(( 660250624 + 53702656 ))   # vendor_b + vendor_dlkm_b (factory image sizes)
SUPER_METADATA=$(( 1024 * 1024 ))        # first_logical_sector 2048 * 512

for f in "$IMAGES/system.img" "$IMAGES/vendor.img" "$IMAGES/sys_prod.img" \
         "$IMAGES/chip_prod.img" "$BLOBS/halium_system_b.img"; do
    [[ -f "$f" ]] || { echo "Error: $f missing" >&2; exit 1; }
done
mkdir -p "$OUT"

# ---------------------------------------------------------------------------
# halium_apex_b: same as kernel/ansuz/build_super_img.sh. Halium ships
# packed .apex files, which libhybris cannot load from; extract the
# payloads it needs into one ext4 image. Rootless: debugfs + mke2fs -d.
# ---------------------------------------------------------------------------
APEX_IMG="$OUT/../halium_apex_b.raw.img"
if [[ ! -f "$APEX_IMG" || "$BLOBS/halium_system_b.img" -nt "$APEX_IMG" ]]; then
    echo "building halium_apex_b (flattened runtime + i18n + vndk.v34 payloads)"
    APEX_WORK="$(mktemp -d)"
    trap 'rm -rf "$APEX_WORK"' EXIT
    declare -A APEX_SRC=(
        [com.android.runtime]="/system/apex/com.android.runtime.apex"
        [com.android.i18n]="/system/apex/com.android.i18n.apex"
        [com.android.vndk.v34]="/system/system_ext/apex/com.android.vndk.v34.apex"
    )
    for name in "${!APEX_SRC[@]}"; do
        debugfs -R "dump ${APEX_SRC[$name]} $APEX_WORK/$name.apex" \
            "$BLOBS/halium_system_b.img" 2>/dev/null
        [[ -s "$APEX_WORK/$name.apex" ]] || { echo "ERROR: ${APEX_SRC[$name]} not in halium_system_b.img" >&2; exit 1; }
        unzip -o -q "$APEX_WORK/$name.apex" apex_payload.img -d "$APEX_WORK/$name-x"
        mkdir -p "$APEX_WORK/staging/$name"
        debugfs -R "rdump / $APEX_WORK/staging/$name" \
            "$APEX_WORK/$name-x/apex_payload.img" 2> >(grep -v 'changing ownership' >&2)
        rmdir "$APEX_WORK/staging/$name/lost+found" 2>/dev/null || true
    done
    mke2fs -q -t ext4 -d "$APEX_WORK/staging" -L halium_apex "$APEX_IMG.tmp" 192m
    mv "$APEX_IMG.tmp" "$APEX_IMG"
fi
# Label everything halium_file (mke2fs -d writes no SELinux xattrs, and the
# chainload mounts it before the policy loads).
E2FS_BIN="$OHOS_ROOT/out/hybris_generic/clang_x64/thirdparty/e2fsprogs"
APEX_FC="$(mktemp)"
printf '/apex(/.*)?    u:object_r:halium_file:s0\n' > "$APEX_FC"
LD_LIBRARY_PATH="$E2FS_BIN:$OHOS_ROOT/out/hybris_generic/clang_x64/thirdparty/selinux:$OHOS_ROOT/out/hybris_generic/clang_x64/thirdparty/pcre2" \
    "$E2FS_BIN/e2fsdroid" -e -a /apex -S "$APEX_FC" "$APEX_IMG" > /dev/null \
    || { rm -f "$APEX_FC"; echo "ERROR: e2fsdroid could not label $APEX_IMG" >&2; exit 1; }
rm -f "$APEX_FC"

# ---------------------------------------------------------------------------
# Sparse images + manifest + budget
# ---------------------------------------------------------------------------
MANIFEST="$OUT/manifest"
: > "$MANIFEST.tmp"
TOTAL=0
add() {  # name raw-image
    local sz
    sz=$(stat -c %s "$2")
    (( sz % 4096 == 0 )) || { echo "ERROR: $2 is not 4 KiB aligned" >&2; exit 1; }
    if [[ ! -f "$OUT/$1.img" || "$2" -nt "$OUT/$1.img" ]]; then
        "$IMG2SIMG" "$2" "$OUT/$1.img.tmp"
        mv "$OUT/$1.img.tmp" "$OUT/$1.img"
    fi
    echo "$1 $sz $1.img" >> "$MANIFEST.tmp"
    TOTAL=$(( TOTAL + sz ))
    printf '  %-16s %6d MiB  (sparse %4d MiB)\n' "$1" $(( sz >> 20 )) $(( $(stat -c %s "$OUT/$1.img") >> 20 ))
}
echo "partitions:"
add ohos_system_b   "$IMAGES/system.img"
add ohos_vendor_b   "$IMAGES/vendor.img"
add sys_prod_b      "$IMAGES/sys_prod.img"
add chip_prod_b     "$IMAGES/chip_prod.img"
add halium_system_b "$BLOBS/halium_system_b.img"
add halium_apex_b   "$APEX_IMG"
mv "$MANIFEST.tmp" "$MANIFEST"

NEED=$(( TOTAL + STOCK_KEEP ))
LIMIT=$(( SUPER_SIZE - SUPER_METADATA ))
(( GROUP_MAX < LIMIT )) && LIMIT=$GROUP_MAX
printf 'slot b group: ours %d MiB + stock vendor %d MiB = %d MiB of %d MiB\n' \
    $(( TOTAL >> 20 )) $(( STOCK_KEEP >> 20 )) $(( NEED >> 20 )) $(( LIMIT >> 20 ))
if (( NEED > LIMIT )); then
    echo "ERROR: the partitions do not fit in super" >&2
    exit 1
fi
echo "manifest: $MANIFEST"
