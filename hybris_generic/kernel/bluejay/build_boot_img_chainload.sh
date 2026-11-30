#!/bin/bash
#
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
# Licensed under the Apache License, Version 2.0 (the "License").
#
# Build the OHOS boot image for the Google Pixel 6a (bluejay).
#
# The Pixel 6a has no init_boot, and vendor_boot and dtbo stay stock, so
# everything of ours is in one boot.img: the OHOS kernel, the Halium
# initramfs with /init replaced by launcher/init-chainload.sh, and the OHOS
# kernel arguments in the boot image's own cmdline field. The bootloader
# loads the stock vendor ramdisks (first-stage modules, first-stage init)
# and then ours on top, so our /init wins.
#
# Donor: kernel/linux/google-bluejay/out-ohos/boot.img from
# build_kernel.sh (OHOS kernel + the port's Halium initramfs + the UT
# cmdline). The Halium init is kept as /init.halium.
#
# Cmdline: the donor's without `systempart=` (an Ubuntu Touch rootfs
# argument) plus OHOS_CMDLINE_EXTRA. The bootloader puts the DTB bootargs
# first, then this, then the vendor_boot cmdline.
#
# Bring-up: BRINGUP_TIMER (default 600 s, 0 = off) adds
# oniro.bringup_timer=<s>; init-chainload.sh then reboots to the bootloader
# unless /data/local/tmp/.bringup-ok appears in time.
#
# Output: out/hybris_generic/bluejay/boot-chainload.img (64 MiB with the
# AVB hash footer; the port's test key when present, orange state).
#
# usage: build_boot_img_chainload.sh

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OHOS_ROOT="$(cd "$HERE/../../../../../.." && pwd)"
PORT="$OHOS_ROOT/kernel/linux/google-bluejay"
LAUNCHER="$OHOS_ROOT/device/board/oniro/hybris_generic/launcher"
DONOR="${DONOR_BOOT:-$PORT/out-ohos/boot.img}"
CHAINLOAD_INIT="${CHAINLOAD_INIT:-$LAUNCHER/init-chainload.sh}"
MKBOOT_DIR="$PORT/workdir/downloads/android_system_tools_mkbootimg"
MKBOOTIMG="$MKBOOT_DIR/mkbootimg.py"
UNPACK_BOOTIMG="$MKBOOT_DIR/unpack_bootimg.py"
AVBTOOL="$PORT/workdir/downloads/avb/avbtool"
CLANG="$PORT/workdir/downloads/linux-x86/clang-r487747c/bin/clang"
AVB_KEY="$PORT/rsa4096_boot.pem"
BOOT_PART_SIZE=67108864
OUT_DIR="$OHOS_ROOT/out/hybris_generic/bluejay"
OUTPUT="$OUT_DIR/boot-chainload.img"

BRINGUP_TIMER="${BRINGUP_TIMER:-600}"
OHOS_CMDLINE_EXTRA="ohos.boot.hardware=bluejay lsm=selinux log_buf_len=4M"
[ "$BRINGUP_TIMER" != 0 ] && OHOS_CMDLINE_EXTRA="$OHOS_CMDLINE_EXTRA oniro.bringup_timer=$BRINGUP_TIMER"
[ -n "${OHOS_CMDLINE_DEBUG:-}" ] && OHOS_CMDLINE_EXTRA="$OHOS_CMDLINE_EXTRA $OHOS_CMDLINE_DEBUG"

for f in "$DONOR" "$CHAINLOAD_INIT" "$MKBOOTIMG" "$UNPACK_BOOTIMG" "$AVBTOOL" "$CLANG"; do
    [ -e "$f" ] || { echo "Error: $f missing (run kernel/bluejay/build_kernel.sh)" >&2; exit 1; }
done
mkdir -p "$OUT_DIR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Unpacking donor $DONOR..."
python3 "$UNPACK_BOOTIMG" --boot_img "$DONOR" --out "$WORK/un" > /dev/null
DONOR_CMDLINE="$(python3 "$UNPACK_BOOTIMG" --boot_img "$DONOR" --out "$WORK/un2" --format=mkbootimg |
    python3 -c 'import shlex,sys; a=shlex.split(sys.stdin.read()); print(a[a.index("--cmdline")+1] if "--cmdline" in a else "")')"
CMDLINE="$(echo "$DONOR_CMDLINE" | tr ' ' '\n' | grep -v '^systempart=' | grep -v '^$' | tr '\n' ' ')"
CMDLINE="${CMDLINE}${OHOS_CMDLINE_EXTRA}"

# The ramdisk is two concatenated LZ4 legacy frames (Halium initramfs +
# the port's ramdisk-overlay); cpio stops at the first trailer, so extract
# each frame in order into one tree.
mkdir -p "$WORK/rd"
python3 - "$WORK/un/ramdisk" "$WORK/rd" "$WORK" <<'PYEOF'
import os, subprocess, sys
src, stage, work = sys.argv[1:4]
data = open(src, 'rb').read()
pos = [i for i in range(len(data) - 4) if data[i:i + 4] == b'\x02\x21\x4c\x18']
if not pos or pos[0] != 0:
    sys.exit('ramdisk is not LZ4 legacy')
pos.append(len(data))
for k in range(len(pos) - 1):
    frame = os.path.join(work, f'f{k}.lz4')
    open(frame, 'wb').write(data[pos[k]:pos[k + 1]])
    subprocess.run(f'lz4 -dc "{frame}" | cpio -idmu --quiet', shell=True, cwd=stage, check=True)
print(f'extracted {len(pos) - 1} lz4 frame(s)')
PYEOF
[ -f "$WORK/rd/init" ] || { echo "Error: donor ramdisk has no /init" >&2; exit 1; }
[ -x "$WORK/rd/sbin/parse-android-dynparts" ] || { echo "Error: donor ramdisk has no parse-android-dynparts" >&2; exit 1; }

cp -a "$WORK/rd/init" "$WORK/rd/init.halium"
sed 's/@HYBRIS_DEVICE@/bluejay/' "$CHAINLOAD_INIT" > "$WORK/rd/init"
"$CLANG" --target=aarch64-linux-gnu -static -nostdlib -fuse-ld=lld -O2 \
    -fno-stack-protector -o "$WORK/rd/bin/rebootbl" "$LAUNCHER/rebootbl.c"
chmod 0755 "$WORK/rd/init" "$WORK/rd/init.halium" "$WORK/rd/bin/rebootbl"

# One LZ4 legacy frame (the kernel cannot decode v1.4+ frames), everything
# root-owned (suid helpers break otherwise).
( cd "$WORK/rd" && find . -mindepth 1 -printf '%P\n' | sort \
    | cpio -o -H newc --owner=+0:+0 --quiet ) > "$WORK/rd.cpio"
lz4 -9 -l -c < "$WORK/rd.cpio" > "$WORK/rd.lz4"

python3 "$MKBOOTIMG" \
    --kernel "$WORK/un/kernel" \
    --ramdisk "$WORK/rd.lz4" \
    --cmdline "$CMDLINE" \
    --header_version 4 \
    --os_version 17.0.0 \
    --os_patch_level 2026-07 \
    --output "$OUTPUT"

AVB_ARGS=()
[ -f "$AVB_KEY" ] && AVB_ARGS=(--key "$AVB_KEY" --algorithm SHA256_RSA4096)
"$AVBTOOL" add_hash_footer --image "$OUTPUT" --partition_name boot \
    --partition_size "$BOOT_PART_SIZE" "${AVB_ARGS[@]}"

echo
echo "Built $OUTPUT"
echo "  cmdline: $CMDLINE"
sha256sum "$OUTPUT"
echo "RAM boot (bootloader fastboot): fastboot boot $OUTPUT"
