#!/bin/bash
#
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
# Licensed under the Apache License, Version 2.0 (the "License").
#
# Flash a native-boot OHOS build to a hybris_generic device sitting in LK
# fastboot.  One pass, no fastbootd switch, slot _a.
#
# Devices (-d/--device, or $HYBRIS_DEVICE):
#
#   x23   Volla Phone X23 (vidofnir) — MT6789, Halium 12, boot header v2
#     super          <- out/hybris_generic/super.img               (kernel/x23/build_super_img.sh)
#     boot_a         <- out/hybris_generic/boot-chainload.img      (kernel/x23/build_boot_img_chainload.sh)
#     vendor_boot_a  <- kernel/linux/volla-vidofnir/out/vendor_boot.img
#                       OPTIONAL — only exists once the OHOS-patched kernel
#                       is in the chainload; it replaces vendor_boot's kernel
#                       modules so vermagic matches the running kernel.
#                       Without matching modules /dev/access_token_id and
#                       many other drivers fail to load.
#
#   ansuz Volla Phone Plinius (ansuz) — MT6878, Halium 14, boot header v4
#     super          <- out/hybris_generic/super.img               (kernel/ansuz/build_super_img.sh)
#     boot_a         <- kernel/linux/volla-ansuz/out/boot.img      (kernel/ansuz/build_kernel.sh)
#     init_boot_a    <- out/hybris_generic/init_boot-chainload.img (kernel/ansuz/build_init_boot_chainload.sh)
#     vendor_boot_a  <- out/hybris_generic/vendor_boot-ohos.img    (same script; carries
#                       "ohos.boot.hardware=ansuz lsm=selinux" — NEVER flash this under UT)
#     --firmware adds, flashed first: halium-blobs/ansuz/firmware/<part>.img
#                       -> <part>_a (pull-halium-blobs.sh -d ansuz: the UT
#                       channel's firmware set — dtbo, lk, preloader, modem,
#                       scp, ...).  Needed once per phone after a firmware pin
#                       bump: vendor_dlkm in super and the dtbo must be the
#                       same generation as the kernel modules.
#
#   bluejay Google Pixel 6a (bluejay) — gs101, Halium 16, slot b only.  A
#     different flow, through fastbootd: see flash_bluejay below and
#     `flash-native.sh --help`.
#
#   mimir Volla Tablet (mimir) — MT8781, Halium 13, boot header v4
#     super          <- out/hybris_generic/mimir/super.img          (kernel/mimir/build_super_img.sh)
#     boot_a         <- out/hybris_generic/mimir/boot-chainload.img (kernel/mimir/build_boot_img_chainload.sh)
#     vendor_boot_a  <- kernel/linux/volla-mimir/out/vendor_boot.img (kernel/mimir/build_kernel.sh;
#                       carries "hardware=mimir" and the matching modules)
#     dtbo_a         <- kernel/linux/volla-mimir/out/dtbo.img
#     --firmware adds, flashed first: halium-blobs/mimir/firmware/<part>.img
#                       -> <part>_a and firmware/unslotted/<part>.img -> <part>
#                       (pull-halium-blobs.sh -d mimir: the Android 13 set
#                       ubports-installer flashes — preloader, lk, tee, modem,
#                       co-processors, vbmeta with verity off, csci, logo).
#                       Needed once, coming from Volla OS: its newer
#                       firmware does not match the Halium 13 vendor.
#     Then `set_active a` — last, so a failed flash leaves the slot alone.
#
# `super` carries the OHOS partitions *and* the Halium ones, and its LP
# geometry is per-device: flash only a super.img produced by the matching
# kernel/<device>/build_super_img.sh.
#
# No fastbootd switch.  `super` is an ordinary *physical* partition in the
# GPT and build_super_img.sh produces a complete lpmake image (LP metadata
# + every sub-partition baked in), so LK fastboot can write it raw.
# fastbootd is only needed to flash an *individual logical* partition
# (`fastboot flash system_a …`), which this script never does.  Skipping
# fastbootd also avoids the Halium-boot splash hang that can leave the
# device unable to reach userspace fastboot.
#
# Getting the device into LK fastboot:
#   from OHOS: hdc shell "param set ohos.startup.powerctrl reboot,bootloader"
#   from UT:   adb shell "echo <pw> | sudo -S systemctl reboot --reboot-argument=bootloader"
#   by hand:   power off, hold Vol-Down + Power, select `fastboot`
#
# Restoring the stock/UT install:
#   x23:   out/hybris_generic/backups/boot_a.bak
#   ansuz: halium-blobs/ansuz/backups/{boot,init_boot,vendor_boot}_a.img
#          (super's UT rootfs lives in system_a, which we overwrite — a full
#           UT restore additionally needs the channel rootfs push, plan P9)
#
# Wiping /data (-w/--wipe) erases the `userdata` partition rather than
# writing an image to it; OHOS reformats it on the next boot, because
# fstab.<device> marks /data `formattable` and init falls back to a format
# once e2fsck cannot repair the erased partition.  Use it for a clean-slate
# factory reset, or when coming from stock VollaOS / UT — their f2fs + FBE
# /data cannot be mounted by OHOS at all.  `--wipe=userdata,metadata` also
# clears Android's FBE key blob, which a later stock restore expects empty.
#
# Host prerequisites: `fastboot` (Android platform-tools) on whichever host
# the phone is plugged into — this one, or the `--remote` ssh host.
#
# Usage:  ./flash-native.sh -d <device> [options]        (--help for the rest)

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OHOS_ROOT="$(cd "$HERE/../../../../../.." && pwd)"
OUT="${OUT:-$OHOS_ROOT/out/hybris_generic}"

DEVICE="${HYBRIS_DEVICE:-}"
REMOTE="${FLASH_REMOTE:-}"                       # empty = phone on this host
REMOTE_DIR="${FLASH_REMOTE_DIR:-/tmp/flash-native}"
SERIAL=""
ONLY=""
WIPE=0
WIPE_PARTS="userdata"
REBOOT=1
DRY_RUN=0
FIRMWARE=0
BJ_PARTS=""
BJ_DELETE_UT=0
BJ_BOOT=ram
BJ_STOCK_BOOT=1
declare -a IMAGE_OVERRIDES=()

usage() {
    cat <<'EOF'
Usage: flash-native.sh -d <device> [options]

Flash a native-boot OHOS build to a hybris_generic device in LK fastboot.

Devices:
  x23   | vidofnir   Volla Phone X23      super, boot_a, [vendor_boot_a]
  ansuz | plinius    Volla Phone Plinius  super, boot_a, init_boot_a, vendor_boot_a
  bluejay | pixel6a  Google Pixel 6a      logical partitions in fastbootd, boot_b;
                     options of its own, see the end of this text
  mimir | tablet     Volla Tablet         super, boot_a, vendor_boot_a, dtbo_a;
                     then makes slot a active

Options:
  -d, --device NAME        device to flash                    (env HYBRIS_DEVICE)
  -r, --remote [USER@]HOST run fastboot on HOST over ssh instead of on this
                           machine; the images are staged there with scp
                           first.  Use this when the phone is plugged into a
                           relay box (e.g. a Raspberry Pi) rather than into
                           the build host.                    (env FLASH_REMOTE)
      --remote-dir DIR     staging directory on HOST      (env FLASH_REMOTE_DIR)
                           (default: /tmp/flash-native; cleaned up afterwards)
  -s, --serial SERIAL      pass `-s SERIAL` to fastboot (several devices attached)
      --only LIST          comma-separated partitions to flash, e.g.
                           --only boot_a,init_boot_a  (skips the 3 GB super);
                           --only none flashes nothing — pair it with --wipe
      --image PART=PATH    override the image flashed to PART (repeatable)
      --firmware           ansuz, mimir: also flash the firmware set from
                           halium-blobs/<device>/firmware/ (dtbo, lk, preloader,
                           co-processors) to slot a, before the OS images
  -w, --wipe               wipe /data: erase the `userdata` partition before
                           flashing (OHOS reformats it on the next boot).
                           A factory reset — ALL user data is lost.
      --wipe=LIST          wipe those partitions instead of just `userdata`,
                           e.g. --wipe=userdata,metadata
      --no-reboot          leave the device in fastboot when done
  -n, --dry-run            print the commands instead of running them
  -h, --help               this text

Examples:
  # phone plugged into this host — the normal case
  ./flash-native.sh -d ansuz

  # phone plugged into an ssh-reachable relay box
  ./flash-native.sh -d ansuz --remote usb-host

  # kernel-only rebuild: skip super, keep the device in fastboot
  ./flash-native.sh -d x23 --only boot_a --no-reboot

  # reflash everything and start from a clean /data
  ./flash-native.sh -d ansuz --wipe

  # factory reset only: wipe /data, flash nothing
  ./flash-native.sh -d ansuz --only none --wipe

  # after a firmware pin bump: firmware set + OS images, clean /data
  ./flash-native.sh -d ansuz --firmware --wipe

Google Pixel 6a (-d bluejay).  Slot b only, stock firmware kept.  Starts in
the bootloader's fastboot.  Steps, each skippable:
  1. boot_b <- the stock factory boot.img (fastbootd lives in its recovery
     path; a Halium boot.img on boot_b cannot reach fastbootd)
  2. reboot to fastbootd; create/resize and flash every partition of
     out/hybris_generic/bluejay/partitions/manifest (build_partition_imgs.sh)
  3. back to the bootloader; --wipe: erase userdata (and metadata with
     --wipe=userdata,metadata)
  4. RAM-boot, flash or leave boot_b
Options for bluejay:
      --parts LIST         logical partitions to flash (default: all in the
                           manifest); --parts none skips fastbootd
      --delete-ut          delete Ubuntu Touch's system_b first (needed once:
                           the OHOS partitions do not fit next to it)
      --boot ram|flash|none  ram (default): fastboot boot the chainload image;
                           flash: write it to boot_b and reboot; none: stay
      --no-stock-boot      skip step 1 (boot_b already holds the stock image)
      -w, --wipe[=LIST]    userdata and/or metadata only
  -r, -s, -n as above.  Never touched: slot a, vendor_b, vendor_dlkm_b, and
  every physical partition except boot_b, userdata and metadata.
  # first install over Ubuntu Touch
  ./flash-native.sh -d bluejay --remote frankpi --delete-ut --wipe=userdata,metadata
  # update one partition
  ./flash-native.sh -d bluejay --remote frankpi --parts ohos_system_b --no-stock-boot
  # RAM boot only
  ./flash-native.sh -d bluejay --remote frankpi --parts none --no-stock-boot
EOF
}

die() { echo "Error: $*" >&2; exit 1; }

need_val() { [[ $# -ge 2 ]] || die "$1 requires a value"; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        -d|--device)     need_val "$@"; DEVICE="$2"; shift 2 ;;
        --device=*)      DEVICE="${1#*=}"; shift ;;
        -r|--remote)     need_val "$@"; REMOTE="$2"; shift 2 ;;
        --remote=*)      REMOTE="${1#*=}"; shift ;;
        --remote-dir)    need_val "$@"; REMOTE_DIR="$2"; shift 2 ;;
        --remote-dir=*)  REMOTE_DIR="${1#*=}"; shift ;;
        -s|--serial)     need_val "$@"; SERIAL="$2"; shift 2 ;;
        --serial=*)      SERIAL="${1#*=}"; shift ;;
        --only)          need_val "$@"; ONLY="$2"; shift 2 ;;
        --only=*)        ONLY="${1#*=}"; shift ;;
        --image)         need_val "$@"; IMAGE_OVERRIDES+=("$2"); shift 2 ;;
        --image=*)       IMAGE_OVERRIDES+=("${1#*=}"); shift ;;
        -w|--wipe)       WIPE=1; shift ;;
        --wipe=*)        WIPE=1; WIPE_PARTS="${1#*=}"; shift ;;
        --no-reboot)     REBOOT=0; shift ;;
        --firmware)      FIRMWARE=1; shift ;;
        -n|--dry-run)    DRY_RUN=1; shift ;;
        --parts)         need_val "$@"; BJ_PARTS="$2"; shift 2 ;;
        --parts=*)       BJ_PARTS="${1#*=}"; shift ;;
        --delete-ut)     BJ_DELETE_UT=1; shift ;;
        --boot)          need_val "$@"; BJ_BOOT="$2"; shift 2 ;;
        --boot=*)        BJ_BOOT="${1#*=}"; shift ;;
        --no-stock-boot) BJ_STOCK_BOOT=0; shift ;;
        -h|--help)       usage; exit 0 ;;
        *)               echo "Unknown argument: $1" >&2; echo >&2; usage >&2; exit 2 ;;
    esac
done

# ---------------------------------------------------------------------------
# Device table — partition name, image, and whether it must exist.
# ---------------------------------------------------------------------------
declare -a PART=() IMG=() REQ=()
SET_ACTIVE=""
add_artifact() { PART+=("$1"); IMG+=("$2"); REQ+=("$3"); }

case "$DEVICE" in
    x23|vidofnir)
        DEVICE="x23"
        DEVICE_LABEL="Volla Phone X23 (vidofnir)"
        add_artifact super         "$OUT/super.img"          required
        add_artifact boot_a        "$OUT/boot-chainload.img" required
        add_artifact vendor_boot_a \
            "${OHOS_VENDOR_BOOT:-$OHOS_ROOT/kernel/linux/volla-vidofnir/out/vendor_boot.img}" optional
        ;;
    ansuz|plinius)
        DEVICE="ansuz"
        DEVICE_LABEL="Volla Phone Plinius (ansuz)"
        if (( FIRMWARE )); then
            FW_DIR="$HERE/../../halium-blobs/ansuz/firmware"
            [[ -d "$FW_DIR" ]] || die "--firmware: $FW_DIR missing — run pull-halium-blobs.sh -d ansuz"
            for fw in "$FW_DIR"/*.img; do
                fw_part="$(basename "$fw" .img)"
                add_artifact "${fw_part}_a" "$(cd "$(dirname "$fw")" && pwd)/$(basename "$fw")" required
            done
        fi
        add_artifact super         "$OUT/super.img"                          required
        add_artifact boot_a        "$OHOS_ROOT/kernel/linux/volla-ansuz/out/boot.img" required
        add_artifact init_boot_a   "$OUT/init_boot-chainload.img"            required
        add_artifact vendor_boot_a "$OUT/vendor_boot-ohos.img"               required
        ;;
    bluejay|pixel6a)
        DEVICE="bluejay"
        DEVICE_LABEL="Google Pixel 6a (bluejay)"
        ;;
    mimir|tablet)
        DEVICE="mimir"
        DEVICE_LABEL="Volla Tablet (mimir)"
        if (( FIRMWARE )); then
            FW_DIR="$(cd "$HERE/../../halium-blobs/mimir" 2>/dev/null && pwd)/firmware"
            [[ -d "$FW_DIR" ]] || die "--firmware: halium-blobs/mimir/firmware missing — run pull-halium-blobs.sh -d mimir"
            for fw in "$FW_DIR"/*.img; do
                add_artifact "$(basename "$fw" .img)_a" "$fw" required
            done
            for fw in "$FW_DIR"/unslotted/*.img; do
                add_artifact "$(basename "$fw" .img)" "$fw" required
            done
        fi
        add_artifact super         "$OUT/mimir/super.img"          required
        add_artifact boot_a        "$OUT/mimir/boot-chainload.img" required
        add_artifact vendor_boot_a "$OHOS_ROOT/kernel/linux/volla-mimir/out/vendor_boot.img" required
        add_artifact dtbo_a        "$OHOS_ROOT/kernel/linux/volla-mimir/out/dtbo.img"        required
        SET_ACTIVE=a
        ;;
    "")
        die "no device selected — pass -d x23, -d ansuz, -d bluejay or -d mimir (or set HYBRIS_DEVICE)"
        ;;
    *)
        die "unknown device '$DEVICE' — known: x23 (vidofnir), ansuz (plinius), bluejay (pixel6a), mimir (tablet)"
        ;;
esac

(( ! FIRMWARE )) || [[ "$DEVICE" == ansuz || "$DEVICE" == mimir ]] || die "--firmware is ansuz/mimir-only"
if [[ "$DEVICE" != bluejay ]]; then
    [[ -z "$BJ_PARTS" && $BJ_DELETE_UT == 0 && $BJ_BOOT == ram && $BJ_STOCK_BOOT == 1 ]] \
        || die "--parts, --delete-ut, --boot and --no-stock-boot are bluejay-only"
else
    [[ -z "$ONLY" && ${#IMAGE_OVERRIDES[@]} == 0 ]] \
        || die "bluejay: use --parts instead of --only/--image"
fi

if [[ "$DEVICE" != bluejay ]]; then
# --image PART=PATH overrides
for ov in ${IMAGE_OVERRIDES[@]+"${IMAGE_OVERRIDES[@]}"}; do
    [[ "$ov" == *=* ]] || die "--image expects PART=PATH, got '$ov'"
    ov_part="${ov%%=*}"; ov_path="${ov#*=}"
    found=0
    for i in "${!PART[@]}"; do
        if [[ "${PART[$i]}" == "$ov_part" ]]; then
            IMG[$i]="$ov_path"; REQ[$i]="required"; found=1
        fi
    done
    (( found )) || die "--image: '$ov_part' is not a partition of $DEVICE (${PART[*]})"
done

# --only LIST filter.  `--only none` selects nothing — for a wipe-only run.
if [[ "$ONLY" == "none" ]]; then
    PART=(); IMG=(); REQ=()
elif [[ -n "$ONLY" ]]; then
    IFS=',' read -r -a want <<< "$ONLY"
    for w in "${want[@]}"; do
        [[ " ${PART[*]} " == *" $w "* ]] \
            || die "--only: '$w' is not a partition of $DEVICE (${PART[*]})"
    done
    declare -a sel_part=() sel_img=() sel_req=()
    for i in "${!PART[@]}"; do
        if [[ " ${want[*]} " == *" ${PART[$i]} "* ]]; then
            sel_part+=("${PART[$i]}"); sel_img+=("${IMG[$i]}"); sel_req+=(required)
        fi
    done
    PART=("${sel_part[@]}"); IMG=("${sel_img[@]}"); REQ=("${sel_req[@]}")
fi

# --wipe LIST.  These are erased, not written, so they need no image and are
# not slotted (`userdata`, not `userdata_a`).
declare -a WIPE_LIST=()
if (( WIPE )); then
    IFS=',' read -r -a WIPE_LIST <<< "$WIPE_PARTS"
    (( ${#WIPE_LIST[@]} )) || die "--wipe: empty partition list"
    for w in "${WIPE_LIST[@]}"; do
        [[ "$w" =~ ^[A-Za-z0-9_.-]+$ ]] || die "--wipe: '$w' is not a partition name"
    done
fi

# Drop missing optional images; a missing required one is fatal.
declare -a keep_part=() keep_img=()
if (( ${#PART[@]} )); then
    for i in "${!PART[@]}"; do
        if [[ -f "${IMG[$i]}" ]]; then
            keep_part+=("${PART[$i]}"); keep_img+=("${IMG[$i]}")
        elif [[ "${REQ[$i]}" == "required" ]]; then
            die "${IMG[$i]} missing (needed for ${PART[$i]}) — build it first"
        else
            echo "Note: ${IMG[$i]} not present — skipping ${PART[$i]}"
        fi
    done
fi
(( ${#keep_part[@]} || WIPE )) || die "nothing to flash"
PART=(${keep_part[@]+"${keep_part[@]}"}); IMG=(${keep_img[@]+"${keep_img[@]}"})

fi  # not bluejay

# ---------------------------------------------------------------------------
# Command plumbing — everything below runs either locally or over ssh.
# ---------------------------------------------------------------------------
# Join args into one shell-safe command string (for `ssh host "<cmd>"` and
# for --dry-run output).  Only the args that need it get quoted, so the
# printed commands stay copy-pasteable.
quote() {
    local a
    local -a out=()
    for a in "$@"; do
        if [[ "$a" =~ ^[A-Za-z0-9_@%+=:,./-]+$ ]]; then
            out+=("$a")
        else
            out+=("'${a//\'/\'\\\'\'}'")
        fi
    done
    echo "${out[*]}"
}

run() {                     # honour --dry-run
    if (( DRY_RUN )); then
        printf '+ %s\n' "$(quote "$@")"
    else
        "$@"
    fi
}

sh_remote() { run ssh "$REMOTE" "$(quote "$@")"; }

fb() {                      # one fastboot invocation
    local -a cmd=(fastboot)
    if [[ -n "$SERIAL" ]]; then cmd+=(-s "$SERIAL"); fi
    cmd+=("$@")
    if [[ -n "$REMOTE" ]]; then
        sh_remote "${cmd[@]}"
    else
        run "${cmd[@]}"
    fi
}

fb_query() {                # read-only fastboot, always executed
    if [[ -n "$REMOTE" ]]; then
        ssh "$REMOTE" "$(quote fastboot "$@")" 2>&1
    else
        fastboot "$@" 2>&1
    fi
}

human() { numfmt --to=iec --suffix=B "$(stat -c %s "$1")" 2>/dev/null || echo "?"; }

# ---------------------------------------------------------------------------
# Pre-flight
# ---------------------------------------------------------------------------
if [[ -n "$REMOTE" ]]; then
    rc=0; ssh "$REMOTE" 'command -v fastboot >/dev/null' || rc=$?
    if (( rc == 255 )); then
        die "cannot ssh to '$REMOTE' — check the host name / your ~/.ssh/config"
    elif (( rc != 0 )); then
        die "no fastboot on $REMOTE (install android-tools-fastboot there)"
    fi
else
    command -v fastboot >/dev/null \
        || die "fastboot not found — install Android platform-tools"
fi

if (( ! DRY_RUN )); then
    devs="$(fb_query devices || true)"
    # One "<serial><TAB><description>" line per device.  The description is
    # "fastboot" with platform-tools, but some builds (Debian's 34.0.5 on the
    # Pi rig) print the USB product string there instead.
    devs="$(grep -cE '^[[:alnum:]]+[[:space:]]' <<< "$devs" || true)"
    (( devs > 0 )) || die "no device in fastboot${REMOTE:+ behind $REMOTE} — reboot the phone into LK fastboot first:
  from OHOS: hdc shell \"param set ohos.startup.powerctrl reboot,bootloader\"
  by hand:   power off, hold Vol-Down + Power, select \`fastboot\`"
    if [[ -n "$SERIAL" ]]; then
        fb_query devices | grep -q "^$SERIAL[[:space:]]" \
            || die "serial '$SERIAL' is not in fastboot${REMOTE:+ behind $REMOTE}"
    fi
fi

# ---------------------------------------------------------------------------
# Google Pixel 6a (bluejay)
# ---------------------------------------------------------------------------
# The only partitions this may write, erase, create, resize or delete (plus
# deleting Ubuntu Touch's system_b).  The stock vendor_b / vendor_dlkm_b,
# slot a, the bootloader, modem, efs, persist, devinfo, vbmeta, vendor_boot
# and dtbo are never named here, and no slot or lock command is sent.
BJ_ALLOWED=" boot_b ohos_system_b ohos_vendor_b sys_prod_b chip_prod_b halium_system_b halium_apex_b userdata metadata "
BJ_DIR="$OUT/bluejay"
BJ_STOCK_BOOT_IMG="$OHOS_ROOT/device/board/oniro/hybris_generic/halium-blobs/bluejay/factory/boot.img"
BJ_CHAINLOAD="$BJ_DIR/boot-chainload.img"

bj_fb() {                   # fastboot with the partition guard
    local verb="$1" target="${2:-}"
    case "$verb" in
        flash|erase|create-logical-partition|resize-logical-partition)
            [[ "$BJ_ALLOWED" == *" $target "* ]] \
                || die "refusing '$verb $target': not on the bluejay allowlist" ;;
        delete-logical-partition)
            [[ "$target" == system_b || ( "$BJ_ALLOWED" == *" $target "* && "$target" != boot_b ) ]] \
                || die "refusing '$verb $target': not on the bluejay allowlist" ;;
        boot|reboot|reboot-bootloader) ;;
        *) die "refusing fastboot '$verb' on bluejay" ;;
    esac
    fb "$@"
}

# bj_var NAME — a getvar value (empty in dry-run).
bj_var() {
    (( DRY_RUN )) && return 0
    fb_query ${SERIAL:+-s "$SERIAL"} getvar "$1" 2>/dev/null | sed -n "s/^$1: *//p" | head -1
}

# bj_wait yes|no — wait until fastbootd (yes) or the bootloader (no) answers.
bj_wait() {
    local want="$1" i
    if (( DRY_RUN )); then echo "+ (wait for is-userspace: $want)"; return 0; fi
    for i in $(seq 1 90); do
        [[ "$(bj_var is-userspace)" == "$want" ]] && return 0
        sleep 2
    done
    die "timed out waiting for is-userspace: $want"
}

# bj_flash PART IMAGE — stage it on the relay host, then flash it.  The
# rig's relay reaches this host over WiFi (about 1 MB/s), so the staged
# images stay in $REMOTE_DIR/cache and the next run sends only what changed
# (rsync delta + compression; a rebuilt system image differs in a few
# blocks).  The cache holds about 2.4 GB on the relay's tmpfs; without
# rsync on both ends it falls back to scp and drops the file afterwards.
bj_flash() {
    local src="$2"
    if [[ -n "$REMOTE" ]]; then
        if command -v rsync > /dev/null && ssh "$REMOTE" 'command -v rsync' > /dev/null 2>&1; then
            src="$REMOTE_DIR/cache/$1.img"
            sh_remote mkdir -p "$REMOTE_DIR/cache"
            if (( DRY_RUN )); then
                run rsync -z --inplace --no-whole-file --stats "$2" "$REMOTE:$src"
            else
                rsync -z --inplace --no-whole-file --stats "$2" "$REMOTE:$src" \
                    | grep -E '^(Total bytes sent|Total file size)' || true
            fi
            bj_fb flash "$1" "$src"
            return
        fi
        src="$REMOTE_DIR/$1.img"
        sh_remote mkdir -p "$REMOTE_DIR"
        run scp -q "$2" "$REMOTE:$src"
    fi
    bj_fb flash "$1" "$src"
    if [[ -n "$REMOTE" ]]; then sh_remote rm -f "$src"; fi
}

flash_bluejay() {
    local MANIFEST="$BJ_DIR/partitions/manifest"
    local -a names=() sizes=() files=()
    local n sz f w i
    if [[ "$BJ_PARTS" != none ]]; then
        [[ -f "$MANIFEST" ]] || die "$MANIFEST missing — run kernel/bluejay/build_partition_imgs.sh"
        while read -r n sz f; do
            if [[ -z "$BJ_PARTS" || ",$BJ_PARTS," == *",$n,"* ]]; then
                [[ -f "$BJ_DIR/partitions/$f" ]] || die "$BJ_DIR/partitions/$f missing"
                names+=("$n"); sizes+=("$sz"); files+=("$BJ_DIR/partitions/$f")
            fi
        done < "$MANIFEST"
        if [[ -n "$BJ_PARTS" ]]; then
            IFS=',' read -r -a want <<< "$BJ_PARTS"
            for w in "${want[@]}"; do
                [[ " ${names[*]} " == *" $w "* ]] || die "--parts: '$w' is not in $MANIFEST"
            done
        fi
    fi
    # Check every name before the first command, not when its turn comes.
    for n in ${names[@]+"${names[@]}"}; do
        [[ "$BJ_ALLOWED" == *" $n "* && "$n" != boot_b && "$n" != userdata && "$n" != metadata ]] \
            || die "$MANIFEST names '$n', which is not an OHOS/Halium logical partition"
    done
    case "$BJ_BOOT" in
        ram|flash) [[ -f "$BJ_CHAINLOAD" ]] \
            || die "$BJ_CHAINLOAD missing — run kernel/bluejay/build_boot_img_chainload.sh" ;;
        none) ;;
        *) die "--boot takes ram, flash or none" ;;
    esac
    (( ! BJ_STOCK_BOOT )) || [[ -f "$BJ_STOCK_BOOT_IMG" ]] \
        || die "$BJ_STOCK_BOOT_IMG missing — run utils/host/pull-halium-blobs.sh -d bluejay"
    for w in ${WIPE_LIST[@]+"${WIPE_LIST[@]}"}; do
        [[ "$w" == userdata || "$w" == metadata ]] || die "bluejay: --wipe takes userdata and/or metadata only"
    done

    # Pre-flight: the bootloader's fastboot, unlocked, slot b.
    if (( ! DRY_RUN )); then
        [[ "$(bj_var is-userspace)" == no ]] || die "start from the bootloader's fastboot, not fastbootd"
        [[ "$(bj_var unlocked)" == yes ]] || die "the bootloader is not unlocked"
        [[ "$(bj_var current-slot)" == b ]] || die "current slot is not b — this script never changes slots"
    fi

    echo "Device:   bluejay — $DEVICE_LABEL, slot b"
    if [[ -n "$REMOTE" ]]; then
        echo "fastboot: on $REMOTE over ssh${SERIAL:+ [-s $SERIAL]}"
    else
        echo "fastboot: local${SERIAL:+ [-s $SERIAL]}"
    fi
    if (( ${#names[@]} || BJ_DELETE_UT )) && (( BJ_STOCK_BOOT )); then
        echo "boot_b:   <- stock $BJ_STOCK_BOOT_IMG (for fastbootd)"
    fi
    (( ! BJ_DELETE_UT )) || echo "Delete:   system_b (the Ubuntu Touch rootfs)"
    if (( ${#names[@]} )); then
        echo "Logical partitions, in fastbootd:"
        for i in "${!names[@]}"; do
            printf '  %-16s %5d MiB <- %s (%s)\n' "${names[$i]}" $(( sizes[i] >> 20 )) \
                "${files[$i]}" "$(human "${files[$i]}")"
        done
    fi
    (( ! WIPE )) || echo "Wiping:   ${WIPE_LIST[*]} — ALL user data on the device is lost"
    case "$BJ_BOOT" in
        ram)   echo "Boot:     RAM boot of $BJ_CHAINLOAD" ;;
        flash) echo "Boot:     boot_b <- $BJ_CHAINLOAD, then reboot" ;;
        none)  echo "Boot:     none, left in the bootloader" ;;
    esac
    echo

    if (( ${#names[@]} || BJ_DELETE_UT )); then
        if (( BJ_STOCK_BOOT )); then
            echo "==> boot_b <- stock boot.img"
            bj_flash boot_b "$BJ_STOCK_BOOT_IMG"
        fi
        echo "==> Rebooting to fastbootd"
        bj_fb reboot fastboot
        bj_wait yes
        if (( ! DRY_RUN )); then
            mkdir -p "$BJ_DIR"
            fb_query ${SERIAL:+-s "$SERIAL"} getvar all > "$BJ_DIR/getvar-all-fastbootd.txt" 2>&1 || true
            echo "    getvar all saved to $BJ_DIR/getvar-all-fastbootd.txt"
            [[ "$(bj_var current-slot)" == b ]] || die "fastbootd reports a slot other than b"
        fi
        if (( BJ_DELETE_UT )); then
            echo "==> Deleting system_b (Ubuntu Touch)"
            if (( DRY_RUN )) || [[ "$(bj_var is-logical:system_b)" == yes ]]; then
                bj_fb delete-logical-partition system_b
            else
                echo "    no system_b"
            fi
        fi
        for i in "${!names[@]}"; do
            echo "==> [$((i + 1))/${#names[@]}] ${names[$i]}"
            if (( DRY_RUN )) || [[ "$(bj_var "is-logical:${names[$i]}")" == yes ]]; then
                bj_fb resize-logical-partition "${names[$i]}" "${sizes[$i]}"
            else
                bj_fb create-logical-partition "${names[$i]}" "${sizes[$i]}"
            fi
            bj_flash "${names[$i]}" "${files[$i]}"
        done
        echo "==> Back to the bootloader"
        bj_fb reboot-bootloader
        bj_wait no
    fi

    for w in ${WIPE_LIST[@]+"${WIPE_LIST[@]}"}; do
        echo "==> Erasing $w"
        bj_fb erase "$w"
    done

    case "$BJ_BOOT" in
        ram)
            echo "==> RAM boot (boot_b is not changed)"
            if [[ -n "$REMOTE" ]]; then
                sh_remote mkdir -p "$REMOTE_DIR"
                run scp -q "$BJ_CHAINLOAD" "$REMOTE:$REMOTE_DIR/boot-chainload.img"
                bj_fb boot "$REMOTE_DIR/boot-chainload.img"
                sh_remote rm -f "$REMOTE_DIR/boot-chainload.img"
            else
                bj_fb boot "$BJ_CHAINLOAD"
            fi ;;
        flash)
            echo "==> boot_b <- $BJ_CHAINLOAD"
            bj_flash boot_b "$BJ_CHAINLOAD"
            bj_fb reboot ;;
        none)
            echo "==> Done — left in the bootloader's fastboot" ;;
    esac
}

if [[ "$DEVICE" == bluejay ]]; then
    declare -a WIPE_LIST=()
    if (( WIPE )); then IFS=',' read -r -a WIPE_LIST <<< "$WIPE_PARTS"; fi
    flash_bluejay
    exit 0
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo "Device:   $DEVICE — $DEVICE_LABEL"
if [[ -n "$REMOTE" ]]; then
    echo "fastboot: on $REMOTE over ssh${SERIAL:+ [-s $SERIAL]}"
else
    echo "fastboot: local — phone plugged into this host${SERIAL:+ [-s $SERIAL]}"
fi
if (( WIPE )); then
    echo "Wiping:   ${WIPE_LIST[*]} — ALL user data on the device is lost"
fi
if (( ${#PART[@]} )); then
    echo "Flashing:"
    for i in "${!PART[@]}"; do
        printf '  %-14s <- %s (%s)\n' "${PART[$i]}" "${IMG[$i]}" "$(human "${IMG[$i]}")"
    done
else
    echo "Flashing: nothing (--only none)"
fi
echo

# ---------------------------------------------------------------------------
# Wipe.  Before the flash: LK refuses `erase` on some partitions, and finding
# that out after a 3 GB super upload wastes several minutes.  /data is left
# unformatted — OHOS init formats it on the next boot (`formattable` in
# fstab.<device>).
# ---------------------------------------------------------------------------
if (( WIPE )); then
    for w in "${WIPE_LIST[@]}"; do
        echo "==> Erasing $w"
        fb erase "$w"
    done
fi

# ---------------------------------------------------------------------------
# Remote mode: stage the images on the relay host first.  fastboot can only
# flash from a local file, so each image is scp'd to $REMOTE_DIR/<part>.img.
# ---------------------------------------------------------------------------
declare -a SRC=(${IMG[@]+"${IMG[@]}"})
if [[ -n "$REMOTE" ]] && (( ${#PART[@]} )); then
    declare -a stale=()
    for i in "${!PART[@]}"; do
        SRC[$i]="$REMOTE_DIR/${PART[$i]}.img"
        stale+=("${SRC[$i]}")
    done
    echo "==> Staging on $REMOTE:$REMOTE_DIR"
    sh_remote mkdir -p "$REMOTE_DIR"
    sh_remote rm -f "${stale[@]}"
    # rsync -z where both ends have it: the rig's relay is on WiFi, and a
    # sparse super.img compresses to about half.
    use_rsync=0
    if command -v rsync > /dev/null && ssh "$REMOTE" 'command -v rsync' > /dev/null 2>&1; then
        use_rsync=1
    fi
    for i in "${!PART[@]}"; do
        if (( use_rsync )); then
            run rsync -z "${IMG[$i]}" "$REMOTE:${SRC[$i]}"
        else
            run scp "${IMG[$i]}" "$REMOTE:${SRC[$i]}"
        fi
    done
fi

# ---------------------------------------------------------------------------
# Flash
# ---------------------------------------------------------------------------
n=${#PART[@]}
if (( n )); then
    for i in "${!PART[@]}"; do
        echo "==> [$((i + 1))/$n] Flashing ${PART[$i]}"
        fb flash "${PART[$i]}" "${SRC[$i]}"
    done

    if [[ -n "$REMOTE" ]]; then
        sh_remote rm -f "${SRC[@]}"      # the relay's /tmp is usually tmpfs
    fi
fi

# mimir: Volla OS runs from slot b; our images are in slot a.  Switched only
# now, after every flash has succeeded.
if [[ -n "$SET_ACTIVE" ]]; then
    echo "==> Making slot $SET_ACTIVE active"
    fb set_active "$SET_ACTIVE"
fi

if (( REBOOT )); then
    echo "==> Rebooting into native OHOS"
    fb reboot
else
    echo "==> Done — device left in fastboot (--no-reboot)"
fi
