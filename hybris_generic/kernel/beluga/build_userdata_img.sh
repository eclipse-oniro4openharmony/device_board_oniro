#!/bin/bash
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
#
# build_userdata_img.sh <images dir> <hal-droid system dir> <modules dir|-> <output> [size MiB]
#
# One ext4 image for `userdata` with OpenHarmony as plain directories under
# /ohos (see init-beluga.sh for why). Reads the product's system, vendor,
# sys_prod and chip_prod images. The size defaults to the watch's partition.
set -e
here=$(cd "$(dirname "$0")" && pwd)
[ $# -ge 4 ] || { sed -n 5,9p "$0"; exit 1; }
img=$1 hal=$2 mods=$3 out=$4 mib=${5:-4300}
w=$(mktemp -d)
cleanup() { for m in "$w"/m/* "$w/ud"; do mountpoint -q "$m" && sudo umount "$m"; done; rm -rf "$w"/*.txt; rmdir "$w"/m/* "$w/m" "$w/ud" "$w" 2>/dev/null; true; }
trap cleanup EXIT
mkdir -p "$w/m" "$w/ud"
rm -f "$out"; truncate -s "${mib}M" "$out"
# 1 inode per 8 KiB: the bundle manager wants many inodes on /data
mke2fs -q -F -t ext4 -m 0 -i 8192 -L userdata -O ^metadata_csum,^orphan_file "$out" 2>/dev/null \
  || mke2fs -q -F -t ext4 -m 0 -i 8192 -L userdata -O ^metadata_csum "$out"
sudo mount -o loop "$out" "$w/ud"
sudo mkdir -p "$w/ud/ohos"/{root,vendor,sys_prod,chip_prod,data,android}
for p in system:root vendor:vendor sys_prod:sys_prod chip_prod:chip_prod; do
    i=$img/${p%%:*}.img; d=${p##*:}
    [ -f "$i" ] || { echo "no ${p%%:*}.img, left empty"; continue; }
    mkdir -p "$w/m/$d"; sudo mount -o loop,ro,noload "$i" "$w/m/$d"
    sudo cp -a "$w/m/$d/." "$w/ud/ohos/$d/"; sudo rm -rf "$w/ud/ohos/$d/lost+found"
done
r=$w/ud/ohos
sudo chown 1000:1000 "$r/data"; sudo chmod 0771 "$r/data"
sudo mkdir -p "$r/root"/{android,apex,fw,persist,storage,sys_prod,chip_prod,vendor} "$r/vendor/lib/hw" "$r/vendor/lib/egl"
sudo chmod 0644 "$r"/root/system/etc/sandbox/appdata-sandbox*.json
# files laid over the stock Android system partition
sudo mkdir -p "$r/android/system" "$r"/android/{persist_ro,fw} "$r"/android_init/{system,vendor}
sudo cp -r "$hal/lib" "$hal/bin" "$r/android/system/"
sudo ln -s . "$r/android/android"   # /android/vendor resolves in the guest too
sudo install -m 0750 "$here/android/init.rc" "$r/android/init.rc"
# init reads /vendor/etc/init, and androidd looks up the composer service there
sudo install -m 0644 "$here/android/hals.rc" "$r/android_init/vendor/hals.rc"
sudo chown -R 0:0 "$r/android" "$r/android_init"; sudo chmod 0755 "$r"/android/system/bin/*
if [ "$mods" != - ]; then
    sudo mkdir -p "$r/vendor/modules"; sudo cp "$mods"/*.ko "$r/vendor/modules/"; sudo chmod 0644 "$r"/vendor/modules/*
    sudo install -m 0755 "$here/load_modules.sh" "$r/vendor/bin/load_modules.sh"
fi
sudo env TMPDIR="${TMPDIR:-/tmp}" python3 -I "$here/trim_watch.py" "$r"
sudo du -sm "$r"/* ; df -m "$w/ud" | tail -1; df -i "$w/ud" | tail -1
sudo umount "$w/ud"; e2fsck -fn "$out" | tail -1
