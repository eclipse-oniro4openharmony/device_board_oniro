#!/bin/bash
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
#
# build_kernel.sh <work dir> <toolchain prefix>
#
# Fetches the watch's kernel and its audio and WiFi modules at the versions
# AsteroidOS uses, applies AsteroidOS's patches and ours, and builds them.
# Results: <work dir>/out/zImage-dtb and <work dir>/out/modules/*.ko
#
# Run it in the OpenHarmony build container. The tree has the toolchain (gcc 7;
# a kernel from gcc 13 or later does not start, says AsteroidOS):
#   prebuilts/gcc/linux-x86/arm/gcc-linaro-7.5.0-arm-linux-gnueabi/bin/arm-linux-gnueabi-
set -e
here=$(cd "$(dirname "$0")" && pwd)
[ $# = 2 ] || { sed -n 5p "$0"; exit 1; }
mkdir -p "$1"; w=$(cd "$1" && pwd); cross=$(realpath -m "$2")
[ -x "${cross}gcc" ] || { echo "no ${cross}gcc"; exit 1; }
jobs=${JOBS:-$(nproc)}
aosp=https://android.googlesource.com/kernel

get() { # <dir> <url> <commit>
    [ -d "$w/$1/.git" ] || git init -q "$w/$1"
    [ "$(git -C "$w/$1" rev-parse -q --verify HEAD || true)" = "$3" ] && return
    git -C "$w/$1" fetch -q --depth 1 "$2" "$3"
    git -C "$w/$1" checkout -q -f FETCH_HEAD
}
get meta https://github.com/AsteroidOS/meta-smartwatch.git 63f080c010180e82546ee2c1c9e88bc1c7953bf4
get msm $aosp/msm c9e8c2ecb9a8b9453504c12469b73a3947060a4e
get audio $aosp/msm-extra 9c56e30ea127e2c88188db5e2c1637e346ae75a3
get wlan $aosp/msm-modules/wlan 28c211183f34f6a96a03f88ce6ac53b497a0653e

# Start from the clean sources each time, then patch.
recipes=$w/meta/meta-beluga/recipes-kernel
clean() { git -C "$w/$1" checkout -q -f HEAD && git -C "$w/$1" clean -qfdx; }
clean msm; clean audio; clean wlan
sed -n 's#.*file://\(.*\.patch\).*#\1#p' "$recipes/linux/linux-beluga_p.bb" | while read -r p; do
    git -C "$w/msm" apply "$recipes/linux/files/$p"
done
git -C "$w/msm" apply "$here"/patches/*.patch
for p in "$recipes"/modules/linux-audio-modules-beluga/*.patch; do git -C "$w/audio" apply "$p"; done

o=$w/build; mkdir -p "$o" "$w/out/modules"
cp "$here/beluga_defconfig" "$o/.config"
mk() { make ARCH=arm CROSS_COMPILE="$cross" CC="${cross}gcc" -j"$jobs" "$@"; }
mk -C "$w/msm" O="$o" olddefconfig
mk -C "$w/msm" O="$o" zImage-dtb modules dtbs
cp "$o/arch/arm/boot/zImage-dtb" "$w/out/"
for m in audio wlan; do (cd "$w/$m" && mk KERNEL_SRC="$w/msm" O="$o" M="$w/$m"); done
find "$w/audio" "$w/wlan" -name '*.ko' -exec cp -t "$w/out/modules" {} +
"${cross}strip" --strip-debug "$w"/out/modules/*.ko
ls -l "$w/out" ; ls "$w/out/modules" | wc -l
