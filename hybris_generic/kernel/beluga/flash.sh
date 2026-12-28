#!/bin/bash
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
#
# flash.sh <recovery image> <userdata image> [--remote host] --yes-erase-userdata
#
# Writes ONLY `recovery` and `userdata` of an unlocked Oppo Watch 41 mm in
# fastboot mode. Stock boot, system, vendor, persist and the bootloader stay.
# Never relock the watch with this installed: it could not be recovered.
set -e
rec=$1 ud=$2; shift 2 || { sed -n 5p "$0"; exit 1; }
host= ok=
while [ $# -gt 0 ]; do case $1 in --remote) host=$2; shift;; --yes-erase-userdata) ok=1;; *) echo "unknown: $1"; exit 1;; esac; shift; done
[ -f "$rec" ] && [ -f "$ud" ] || { echo "image missing"; exit 1; }
run() { if [ -n "$host" ]; then ssh "$host" "$@"; else bash -c "$*"; fi; }
[ "$(run 'fastboot devices | grep -cw fastboot')" = 1 ] || { echo "need exactly one fastboot device"; exit 1; }
prod=$(run 'fastboot getvar product 2>&1' | sed -n 's/^product: *//p'); unl=$(run 'fastboot getvar unlocked 2>&1' | sed -n 's/^unlocked: *//p')
echo "product=$prod unlocked=$unl"
case $prod in *beluga*) ;; *) echo "not a beluga: stop"; exit 1;; esac
[ "$unl" = yes ] || { echo "bootloader locked: stop"; exit 1; }
[ -n "$ok" ] || { echo "dry run: add --yes-erase-userdata to write recovery and userdata"; exit 0; }
[ "$ud.sparse" -nt "$ud" ] || img2simg "$ud" "$ud.sparse"
d=$(dirname "$ud")
if [ -n "$host" ]; then d=/tmp/beluga-flash; ssh "$host" mkdir -p $d; rsync -a --progress "$rec" "$ud.sparse" "$host:$d/"; r=$d/$(basename "$rec"); else r=$rec; fi
run "fastboot flash recovery $r && fastboot flash userdata $d/$(basename "$ud").sparse"
echo "done: choose Recovery in the bootloader menu to start OpenHarmony"
