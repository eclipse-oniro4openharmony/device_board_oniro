#!/bin/busybox sh
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
#
# /init of the Oppo Watch 41 mm (beluga) boot ramdisk: the counterpart of
# launcher/init-chainload.sh for a watch without `super`.
#
#   p36 system   stock Wear OS 9, system-as-root: read-only, /android
#   p37 vendor   stock vendor: read-only, /android/vendor
#   p3  modem    firmware (vfat): read-only, /android/vendor/firmware_mnt
#   p33 persist  calibration data: read-only
#   p40 userdata OpenHarmony: /ohos/{root,vendor,sys_prod,chip_prod,data}
#
# OpenHarmony lives in plain directories, not loop images: a loop device
# would cache every page twice, and the watch only has 900 MB.

BB=/bin/busybox
export PATH=/bin:/sbin
$BB --install -s /bin 2>/dev/null

mkdir -p /proc /sys /dev /root /ud /tmp /overlay
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs -o nosuid,mode=0755 dev /dev 2>/dev/null
exec > /dev/kmsg 2>&1
log() { echo "[init-beluga] $*"; }
log "starting, $(uname -r)"

part() { # by PARTNAME, so that a wrong table cannot pick a wrong partition
    for u in /sys/class/block/*/uevent; do
        if grep -qx "PARTNAME=$1" "$u" 2>/dev/null; then
            echo "/dev/$(sed -n 's/^DEVNAME=//p' "$u")"
            return 0
        fi
    done
    return 1
}

rescue() {
    log "FATAL: $1"
    mkdir -p /dev/pts /config
    mount -t devpts devpts /dev/pts 2>/dev/null
    mount -t configfs configfs /config 2>/dev/null
    # USB network (NCM) + telnet on 10.15.19.82
    g=/config/usb_gadget/rescue
    if mkdir -p $g 2>/dev/null; then
        echo 0x18d1 > $g/idVendor; echo 0xd001 > $g/idProduct
        mkdir -p $g/strings/0x409 $g/configs/c.1/strings/0x409 $g/functions/ncm.usb0
        echo beluga-rescue > $g/strings/0x409/product
        echo "$1" > $g/configs/c.1/strings/0x409/configuration
        ln -s $g/functions/ncm.usb0 $g/configs/c.1/
        ls /sys/class/udc | head -1 > $g/UDC
        sleep 2
        for i in usb0 ncm0; do ifconfig $i 10.15.19.82 netmask 255.255.255.0 up 2>/dev/null; done
        telnetd -l /bin/sh
    fi
    while true; do sleep 3600; done
}

# A crash of the WiFi/BT chip must restart that chip, not the watch
for f in /sys/bus/msm_subsys/devices/*/restart_level; do
    [ -e "$f" ] && echo related > "$f"
done

n=0
while ! part userdata >/dev/null && [ $n -lt 100 ]; do sleep 0.1; n=$((n+1)); done
UD=$(part userdata) || rescue "no userdata partition"
SYS=$(part system); VEN=$(part vendor); FW=$(part modem); PERSIST=$(part persist)
log "userdata=$UD system=$SYS vendor=$VEN modem=$FW persist=$PERSIST"

mount -t ext4 -o noatime "$UD" /ud || rescue "mount userdata"
# Evidence for a boot nobody can watch: the kernel log of this start, of the
# two before it, and what pstore kept of a crash. In /data/bootlog of the image.
B=/ud/ohos/data/bootlog
mkdir -p $B /pstore
rm -rf $B/2; [ -d $B/1 ] && mv $B/1 $B/2; [ -d $B/0 ] && mv $B/0 $B/1; mkdir -p $B/0
if mount -t pstore pstore /pstore 2>/dev/null; then cp /pstore/* $B/0/ 2>/dev/null; umount /pstore; fi
( i=0; while [ $i -lt 60 ]; do
    dmesg -s 524288 > $B/0/dmesg.new && mv $B/0/dmesg.new $B/0/dmesg; sync
    sleep 3; i=$((i+1))
  done ) </dev/null &

R=/ud/ohos
[ -x $R/root/system/bin/init ] || rescue "no OpenHarmony system in userdata"

mount --bind $R/root /root && mount -o remount,bind,ro /root || rescue "bind root"
for d in vendor sys_prod chip_prod; do
    mount --bind $R/$d /root/$d && mount -o remount,bind,ro /root/$d || rescue "bind $d"
done
mkdir -p $R/data
mount --bind $R/data /root/data || rescue "bind data"

# Files newer than the flashed userdata (bring-up only): /patch/<path>
if [ -d /patch ]; then
    find /patch -type f | while read -r f; do
        # a new file needs something to mount over; the flashed tree is only read-only through /root
        t="${f#/patch/}"
        if [ ! -e "/root/$t" ]; then
            case "$t" in vendor/*|sys_prod/*|chip_prod/*) n="$R/$t" ;; *) n="$R/root/$t" ;; esac
            mkdir -p "${n%/*}"; : > "$n"
        fi
        mount --bind "$f" "/root/${f#/patch/}" && log "patched /${f#/patch/}" || log "patch /${f#/patch/} failed"
    done
fi

# Android: the stock partitions with our files laid over them
mkdir -p /stock
if mount -t ext4 -o ro "$SYS" /stock; then
    mount -t overlay -o ro,lowerdir=$R/android:/stock android /root/android \
        || log "overlay on /android failed"
    mount -t ext4 -o ro "$VEN" /root/android/vendor || log "mount vendor failed"
    mount -t vfat -o ro,uid=1000,gid=1000,fmask=0337,dmask=0227 "$FW" /root/android/vendor/firmware_mnt \
        || log "mount firmware failed"
    mkdir -p /persist_ro
    mount -t ext4 -o ro,noload "$PERSIST" /persist_ro || log "mount persist failed"
    # only our own service list: the stock one starts DRM, NFC, the radio...
    mount --bind $R/android_init/system /root/android/system/etc/init || log "bind system/etc/init failed"
    mount --bind $R/android_init/vendor /root/android/vendor/etc/init || log "bind vendor/etc/init failed"
    mount --bind /persist_ro /root/android/persist_ro
    # libhidl probes these literal paths before it loads the mapper
    for d in hw egl; do
        [ -d /root/vendor/lib/$d ] && mount --bind /root/android/vendor/lib/$d /root/vendor/lib/$d
    done
    [ -d /root/persist ] && mount --bind /persist_ro /root/persist
    # libhybris reads both files from processes that are not root, but the
    # stock ones are mode 0600
    mkdir -p /props; mount -t tmpfs -o size=1M,mode=0755 tmpfs /props
    for d in system vendor; do
        if cat /root/android/$d/build.prop > /props/$d.prop; then
            chmod 0644 /props/$d.prop
            mount --bind /props/$d.prop /root/android/$d/build.prop || log "bind $d/build.prop failed"
        fi
    done
    # One firmware directory for /vendor/firmware and the modem partition.
    # The kernel resolves its path from the root of whoever asks: a kernel
    # thread (this ramdisk), OpenHarmony (/root) or the Android guest. /fw
    # and /android/vendor therefore exist in all three.
    mkdir -p /fw; mount -t tmpfs -o size=1M,mode=0755 tmpfs /fw
    ln -s /root/android /android
    for d in firmware_mnt/image firmware; do
        for f in /android/vendor/$d/*; do
            [ -e "$f" ] && ln -sf "$f" "/fw/${f##*/}"
        done
    done
    mount --bind /fw /root/fw; mount --bind /fw /root/android/fw
    echo -n /fw > /sys/module/firmware_class/parameters/path
    log "firmware files: $(ls /fw | wc -l)"
    # WiFi: the stock files are links into /vendor and /mnt/vendor/persist, which
    # are other directories in OpenHarmony (where kernel threads look once
    # androidd has pivoted). Link to /android/..., valid in all three roots.
    # Without the calibration file the chip times out 40 s after its start.
    if [ -d /android/vendor/firmware/wlan/prima ]; then
        rm -f /fw/wlan; mkdir -p /fw/wlan/prima
        for f in /android/vendor/firmware/wlan/prima/*; do
            t=$(readlink "$f" | sed 's#^/mnt/vendor/persist/#/android/persist_ro/#; s#^/vendor/#/android/vendor/#')
            ln -s "${t:-$f}" "/fw/wlan/prima/${f##*/}"
        done
        for f in /fw/wlan/prima/*; do
            [ -r "$f" ] && log "WiFi file ${f##*/}: $(wc -c < "$f") bytes" || log "WiFi file ${f##*/} -> $(readlink "$f"): unreadable"
        done
    else
        log "no WiFi firmware links"
    fi
    # Our service lists travel in the boot image: quicker to change than userdata
    mount --bind /android-rc/init.rc /root/android/init.rc || log "bind init.rc failed"
    mount --bind /android-rc/hals.rc /root/android/vendor/etc/init/hals.rc || log "bind hals.rc failed"
else
    log "stock system not mounted: no Android HALs"
fi

# what OpenHarmony's first-stage init would have mounted
mount -t tmpfs -o nosuid,mode=0755 tmpfs /root/mnt
mount --make-slave /root/mnt
mkdir -p /root/mnt/data
mount -t tmpfs -o nosuid,mode=0755 tmpfs /root/mnt/data
mount --make-shared /root/mnt/data
mount -t tmpfs -o nosuid,noexec,nodev,mode=0755 tmpfs /root/storage

mkdir -p /dev/block/platform/soc/7824900.sdhci/by-name
for u in /sys/class/block/*/uevent; do
    p=$(sed -n 's/^PARTNAME=//p' "$u"); d=$(sed -n 's/^DEVNAME=//p' "$u")
    [ -n "$p" ] && ln -sf "/dev/$d" "/dev/block/platform/soc/7824900.sdhci/by-name/$p"
done
[ -e /dev/block/zram0 ] || ln -s /dev/zram0 /dev/block/zram0
mkdir -p /dev/graphics; ln -sf /dev/fb0 /dev/graphics/fb0

for d in dev proc sys; do mount --move /$d /root/$d || rescue "move $d"; done
exec > /root/dev/kmsg 2>&1
log "starting OpenHarmony init"
exec /bin/env -i OHOS_NATIVE_BOOT=1 PATH=/system/bin:/vendor/bin /bin/chroot /root /system/bin/init --second-stage
