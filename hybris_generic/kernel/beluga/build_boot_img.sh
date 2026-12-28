#!/bin/bash
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
#
# build_boot_img.sh <zImage-dtb> <static ARM busybox> <output image> [dir laid over the flashed system]
set -e
here=$(cd "$(dirname "$0")" && pwd)
[ $# = 3 ] || [ $# = 4 ] || { sed -n 5p "$0"; exit 1; }
kernel=$(realpath "$1"); busybox=$(realpath "$2"); out=$(realpath -m "$3")
file "$busybox" | grep -q 'ELF 32-bit.*ARM.*statically' || { echo "busybox must be a static ARM binary"; exit 1; }
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
mkdir -p "$w"/r/{bin,sbin,proc,sys,dev,root,ud,stock,persist_ro}
install -m 755 "$busybox" "$w/r/bin/busybox"
install -m 755 "$here/init-beluga.sh" "$w/r/init"
install -m 644 -D -t "$w/r/android-rc" "$here/android/init.rc" "$here/android/hals.rc"
[ -z "$4" ] || { mkdir "$w/r/patch"; cp -r "$4/." "$w/r/patch/"; chmod -R u=rwX,go=rX "$w/r/patch"; }
for a in sh mount mkdir grep sed sleep ln ls head echo chroot env ifconfig telnetd; do ln -sf busybox "$w/r/bin/$a"; done
(cd "$w/r" && find . | sort | cpio -o -H newc -R 0:0 --quiet) | gzip -9n > "$w/ramdisk.gz"
python3 "$here/mkbootimg_v0.py" --kernel "$kernel" --ramdisk "$w/ramdisk.gz" --output "$out" \
  --cmdline "androidboot.hardware=beluga ohos.boot.hardware=beluga console=ttyHSL0,115200,n8 androidboot.selinux=permissive androidboot.console=ttyHSL0 msm_rtb.filter=0x237 ehci-hcd.park=3 lpm_levels.sleep_disabled=1 earlycon=msm_hsl_uart,0x78af000 buildvariant=user audit=0 printk.devkmsg=on loop.max_part=7 ${EXTRA_CMDLINE:-}"
size=$(stat -c %s "$out"); echo "$out: $size bytes"
