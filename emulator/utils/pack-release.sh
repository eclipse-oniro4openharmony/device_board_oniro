#!/bin/bash
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
#
# Pack the images of an emulator product into a release archive:
#
#   pack-release.sh PRODUCT OUT.zip [UI_DIR]
#
# UI_DIR is the dist/ directory of https://github.com/frankplus/oniro-emulator-ui,
# the program behind run.sh --display device; it becomes ui/ beside the images.
# The archive holds one directory, images/, which is what `oniro-app emulator
# install` expects. Files are stored plainly: sparse formats unpack corrupted on
# some hosts.
set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }

[ $# -ge 2 ] || die "usage: $0 PRODUCT OUT.zip [UI_DIR]"
product=$1
out=$(realpath -m "$2")
ui=${3:+$(realpath "$3")}
board=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
images=$board/../../../out/$product/packages/phone/images
readme=$board/emulator/release/README_${product#emulator_}.md

[ -f "$images/system.img" ] || die "no images in $images"
[ -f "$readme" ] || die "missing $readme"
[ ! -e "$out" ] || die "$out exists"
stage=$(mktemp -d "$(dirname "$out")/pack.XXXXXX")
trap 'rm -r -- "$stage"' EXIT
mkdir "$stage/images"

files=(ramdisk.img updater.img eng_system.img system.img vendor.img userdata.img run.sh)
case "$product" in
  emulator_arm64) files+=(Image) ;;
  *)              files+=(bzImage run.bat) ;;
esac
case "$product" in
  emulator_watch_*) files+=(watch.html) ;;
esac
for f in "${files[@]}"; do
  cp --sparse=always "$images/$f" "$stage/images/"
done
chmod 0755 "$stage/images/run.sh"
cp "$board/LICENSE" "$stage/images/LICENSE"
cp "$readme" "$stage/images/README.md"
if [ -n "$ui" ]; then
  [ -d "$ui/linux-x86_64" ] || die "no linux-x86_64 in $ui"
  cp -r "$ui" "$stage/images/ui"
fi
(cd "$stage/images" && find . -type f ! -name SHA256SUMS -printf '%P\0' | sort -z |
  xargs -0 -P 8 -n 8 sha256sum | sort -k2 > "$stage/sums" && mv "$stage/sums" SHA256SUMS)
(cd "$stage" && zip -q -r "$out" images)
ls -l "$out"
(cd "$(dirname "$out")" && sha256sum "$(basename "$out")")
