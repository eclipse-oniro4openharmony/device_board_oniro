#!/bin/sh
#
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
# Licensed under the Apache License, Version 2.0 (the "License").
#
# Phase N11 chain-load /init for OHOS native boot.
#
# Boots Halium's kernel + vendor_boot ramdisk, modprobes Halium's vendor
# kernel modules to bring up the block subsystem, mounts the OHOS system_a
# and vendor_a logical partitions from `super`, then `exec chroot`s into
# /system/bin/init.
#
# This script replaces /init inside the Halium boot.img ramdisk; see
# device/board/oniro/hybris_generic/kernel/x23/build_boot_img_chainload.sh
# for how the boot.img is repacked.

# No `set -u` and no `set -e`: busybox ash in the Halium initramfs is
# flaky with strict modes (silent exits on benign empty expansions), and
# we prefer to keep going through best-effort steps.

# Device this image was spliced for.  The splice/build scripts substitute
# the placeholder (kernel/ansuz/build_init_boot_chainload.sh -> "ansuz");
# an unsubstituted placeholder means an X23-era build, where every new
# per-device branch below must stay inert.
HYBRIS_DEVICE="@HYBRIS_DEVICE@"
case "$HYBRIS_DEVICE" in ansuz|bluejay|mimir) ;; *) HYBRIS_DEVICE=x23 ;; esac

# ---------------------------------------------------------------------------
# Stage -1 (ansuz) — recovery/charger passthrough.  On the Plinius the
# chainload lives in init_boot's generic ramdisk, which is ALSO loaded
# for recovery boots (v4 unified recovery: the ABM recovery ramdisk is a
# vendor_boot fragment, cpio-concatenated over us).  A recovery boot is
# "/ramdisk-recovery.img present AND force_normal_boot != 1" — same
# detection as Halium's scripts/halium — and charger boots come in via
# androidboot.mode=charger.  In both cases the preserved Halium init
# (/init.halium, saved by the splice script) must run instead of us, so
# the on-device rescue path keeps working with the chainload installed.
# Detection needs /proc only; mount it briefly and restore virgin state
# before the exec.
# ---------------------------------------------------------------------------
if [ "$HYBRIS_DEVICE" = "ansuz" ] && [ -x /init.halium ]; then
    [ -d /proc ] || mkdir /proc
    mount -t proc proc /proc 2>/dev/null
    pass=""
    normal_boot=""
    grep -qw 'androidboot.force_normal_boot=1' /proc/cmdline 2>/dev/null && normal_boot=y
    grep -q 'androidboot.force_normal_boot = "1"' /proc/bootconfig 2>/dev/null && normal_boot=y
    [ -f /ramdisk-recovery.img ] && [ -z "$normal_boot" ] && pass=recovery
    grep -qw 'androidboot.mode=charger' /proc/cmdline 2>/dev/null && pass=charger
    grep -q 'androidboot.mode = "charger"' /proc/bootconfig 2>/dev/null && pass=charger
    if [ -n "$pass" ]; then
        umount /proc 2>/dev/null
        exec /init.halium
    fi
    umount /proc 2>/dev/null
fi

# ---------------------------------------------------------------------------
# Stage 0 — basic mounts.  The Halium initramfs only has /, /bin, /sbin,
# /etc, /scripts, /usr — every other dir we need we mkdir here.
# ---------------------------------------------------------------------------
[ -d /dev  ] || mkdir -m 0755 /dev
[ -d /root ] || mkdir -m 0700 /root
[ -d /sys  ] || mkdir /sys
[ -d /proc ] || mkdir /proc
[ -d /tmp  ] || mkdir /tmp

mount -t sysfs    -o nodev,noexec,nosuid sysfs /sys
mount -t proc     -o nodev,noexec,nosuid proc  /proc
mount -t devtmpfs -o nosuid,mode=0755    udev  /dev

# Redirect stdout/stderr to kmsg for any later diagnostics.
exec > /dev/kmsg 2>&1
echo "[init-chainload] starting"

# Fatal-error hook.  With no display and no shell console, a bare
# `exec /bin/sh` is a black hole for remote debugging — if the Halium
# ramdisk ships the initramfs panic helper (it does on ansuz), bring up
# the USB RNDIS + telnet rescue instead (device enumerates 18d1:d001
# "Failed to boot", telnet 192.168.2.15:23 from the USB host, DHCP
# served to the host by the device).  Falls back to /bin/sh.
rescue() {
    echo "[init-chainload] FATAL: $1"
    # busybox telnetd needs a pty for its shell; nothing has mounted devpts
    # this early (it accepts and immediately closes the connection).
    mkdir -p /dev/pts
    mount -t devpts -o mode=0620 devpts /dev/pts 2>/dev/null
    if [ -f /scripts/panic/telnet ]; then
        echo "[init-chainload] starting USB telnet rescue"
        sh /scripts/panic/telnet
    fi
    exec /bin/sh
}

# ---------------------------------------------------------------------------
# Stage 1 — load Halium's vendor kernel modules so the block subsystem
# comes up.  Modules live in vendor_boot's ramdisk at /lib/modules/*.ko;
# /lib/modules/modules.load is the ordered list that Halium itself uses
# (see scripts/halium:load_kernel_modules).
#
# Important — kmod's `modprobe` expects module *names* (not full paths)
# and resolves dependencies via modules.dep, which requires the
# /lib/modules/$(uname -r) self-symlink first.  Passing full .ko paths
# bypasses dep resolution and leaves UFS unloaded → no /dev/sdc*.
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# Bring-up reboot timer.  `oniro.bringup_timer=<seconds>` on the cmdline
# (kernel/bluejay/build_boot_img_chainload.sh sets it for bring-up images)
# reboots to the bootloader after that long unless the booted system says
# it is fine: `hdc shell touch /data/local/tmp/.bringup-ok` cancels it.  A
# hung RAM boot on the single remote Pixel then comes back to fastboot
# without a hand on the power key.  The timer runs in a child forked
# before the chroot, so it keeps this initramfs as its root and sees the
# OHOS /data at /root/data.
# ---------------------------------------------------------------------------
bringup_timer=$(sed -n 's/.*oniro\.bringup_timer=\([0-9]*\).*/\1/p' /proc/cmdline)
if [ -n "$bringup_timer" ]; then
    (
        sleep "$bringup_timer"
        if [ ! -e /root/data/local/tmp/.bringup-ok ]; then
            echo "[init-chainload] bring-up timer: ${bringup_timer}s and no /data/local/tmp/.bringup-ok, rebooting to the bootloader" > /dev/kmsg
            sync
            if [ -x /bin/rebootbl ]; then
                /bin/rebootbl bootloader
            fi
            echo b > /proc/sysrq-trigger
        fi
    ) &
    echo "[init-chainload] bring-up timer armed: ${bringup_timer}s"
fi

# bluejay: first-stage modules exactly as the Ubuntu Touch port's
# scripts/halium loads them (proven on this phone), but quiet: verbose
# modprobe on the 115200 console took 40 s, quiet it takes 2.5 s.  The
# stock vendor_boot ramdisk puts the .ko files flat in /lib/modules with a
# modules.dep that kmod cannot use as is, so move them under the kernel
# release and regenerate the dependency files with kmod's depmod
# (/sbin/depmod is busybox).  fips140 is blacklisted by the port's
# etc/modprobe.d/bluejay.conf.  The only first-stage firmware
# (drv2624.bin) sits in /first_stage_ramdisk/lib/firmware, where the
# kernel's default search path does not look.
if [ "$HYBRIS_DEVICE" = "bluejay" ]; then
    kver=$(uname -r)
    [ -e /lib/firmware ] || ln -s /first_stage_ramdisk/lib/firmware /lib/firmware
    if [ ! -e "/lib/modules/$kver" ]; then
        mv /lib/modules "/lib/$kver" && mkdir /lib/modules \
            && mv "/lib/$kver" "/lib/modules/$kver"
    fi
    mkdir -p /etc/modprobe.d
    sed -e 's/blocklist/blacklist/g' "/lib/modules/$kver/modules.blocklist" \
        >> /etc/modprobe.d/blacklist.conf 2>/dev/null
    ln -sf /bin/kmod /sbin/depmod
    ln -sf /bin/kmod /sbin/insmod
    /sbin/depmod -a
    n=0
    while read line; do
        set -- $line
        [ -n "$1" ] || continue
        [ "$1" = "#" ] && continue
        /sbin/modprobe -b "$(basename "$1" .ko)" 2>/dev/null && n=$((n + 1))
    done < "/lib/modules/$kver/modules.load"
    echo "[init-chainload] loaded $n first-stage modules"
fi

cd /lib/modules
[ "$HYBRIS_DEVICE" = "bluejay" ] || ln -sf /lib/modules "/lib/modules/$(uname -r)" 2>/dev/null
if [ "$HYBRIS_DEVICE" != "bluejay" ] && [ -f modules.load ]; then
    while read line; do
        set -- $line
        [ "$1" = "#" ] && continue
        [ -n "$1" ] || continue
        # Skip the Mali GPU stack here — loading mali_kbase this early
        # (before OHOS userspace) panics the kernel.  The .ko files stay
        # bundled in /lib/modules; OHOS loads them post-boot via
        # androidd once the system is up (see phase_n8 §N8.11).
        #
        case "$1" in
            mali_*|mali-*) continue ;;
        esac
        # ansuz: skip the MTK AEE hang detectors.  monitor_hang expects
        # Android AEE daemons on RT_Monitor; aee_hangdet ("the cpu hang
        # detector") counts anomaly rounds (the trailing counter in its
        # [wdk-c] kick lines) and silently hard-resets via aee_reset()
        # when the count hits ~30 — every OHOS boot died at ~535 s with
        # zero kernel output until this was skipped.  Neither module can
        # be rmmod'ed live (D-state kthread / kthread_stop WARN -> hard
        # reset).  watchdog0 (mtk_wdt) stays auto-fed by the kernel
        # watchdog core while /dev/watchdog is unopened.
        if [ "$HYBRIS_DEVICE" = "ansuz" ]; then
            case "$1" in
                monitor_hang*|aee_hangdet*) continue ;;
            esac
        fi
        modprobe -a "$1" 2>/dev/null || true
    done < modules.load
fi

# Load syscon-reboot-mode so OHOS userspace can enter LK fastboot via
# `reboot bootloader` (or `param set ohos.startup.powerctrl reboot,
# bootloader`) without the Vol-Down + Power chord.  The driver's notifier
# matches the cmd string against `mode-*` properties under the watchdog DT
# node and writes the magic into 0x10007024[3:0]; LK reads that on next
# boot.  Halium's modules.load doesn't list these because Android uses a
# different bootloader-handoff path, so we modprobe them explicitly.
modprobe reboot-mode        2>/dev/null || true
modprobe syscon-reboot-mode 2>/dev/null || true

cd /

# Halt instead of silent reboot on any kernel panic — easier to diagnose.
# bluejay: the single remote unit has the UART for diagnosis and nobody at
# the power key, so reboot after 10 s instead (the panic is on the UART).
if [ "$HYBRIS_DEVICE" = "bluejay" ]; then
    echo 10 > /proc/sys/kernel/panic 2>/dev/null
else
    echo 0 > /proc/sys/kernel/panic 2>/dev/null
fi

# ---------------------------------------------------------------------------
# Logical partition names.  The Volla phones use slot a and the OHOS names
# (system_a, vendor_a, …) plus halium_* for the Android blobs.  The Pixel
# 6a keeps the stock vendor_b / vendor_dlkm_b in its slot b group, so the
# OHOS partitions carry an ohos_ prefix there and the Halium vendor *is*
# the stock vendor.  Its slot suffix comes from bootconfig only.
# ---------------------------------------------------------------------------
if [ "$HYBRIS_DEVICE" = "bluejay" ]; then
    s=$(sed -n 's/^androidboot\.slot_suffix = "\(_[ab]\)"$/\1/p' /proc/bootconfig 2>/dev/null | tail -1)
    [ -n "$s" ] || s=_b
    echo "[init-chainload] slot suffix $s"
    P_SYSTEM=ohos_system$s;   P_VENDOR=ohos_vendor$s
    P_SYS_PROD=sys_prod$s;    P_CHIP_PROD=chip_prod$s
    P_HSYSTEM=halium_system$s; P_HVENDOR=vendor$s
    P_HVENDOR_DLKM=vendor_dlkm$s; P_HSYSTEM_DLKM=
    P_HAPEX=halium_apex$s
else
    P_SYSTEM=system_a;        P_VENDOR=vendor_a
    P_SYS_PROD=sys_prod_a;    P_CHIP_PROD=chip_prod_a
    P_HSYSTEM=halium_system_a; P_HVENDOR=halium_vendor_a
    P_HVENDOR_DLKM=halium_vendor_dlkm_a; P_HSYSTEM_DLKM=halium_system_dlkm_a
    P_HAPEX=halium_apex_a
fi

# ---------------------------------------------------------------------------
# Stage 2 — find `super` and unpack the logical partitions inside it.
# ---------------------------------------------------------------------------
SUPER_DEV=""
i=0
while [ -z "$SUPER_DEV" ] && [ "$i" -lt 50 ]; do
    for ueventf in /sys/class/block/*/uevent; do
        partname="$(grep '^PARTNAME=' "$ueventf" 2>/dev/null | cut -d= -f2)"
        devname="$(grep  '^DEVNAME='  "$ueventf" 2>/dev/null | cut -d= -f2)"
        [ "$partname" = "super" ] && SUPER_DEV="/dev/$devname"
    done
    [ -n "$SUPER_DEV" ] && break
    sleep 0.1
    i=$((i + 1))
done
[ -n "$SUPER_DEV" ] || rescue "super not found"
echo "[init-chainload] super = $SUPER_DEV"

# parse-android-dynparts (in Halium's ramdisk) reads the LP metadata and
# emits dmsetup commands that materialise the logical partitions as
# /dev/mapper/<name> via /dev/dm-N.
parse-android-dynparts "$SUPER_DEV" > /tmp/dyn.sh
sh /tmp/dyn.sh

# `dmsetup mknodes` creates /dev/mapper/* symlinks — normally a udev job
# (which doesn't run here).
dmsetup mknodes 2>/dev/null

# Wait for system_a, vendor_a, and sys_prod_a nodes to appear.  chip_prod_a
# is soft-required (no load-bearing params on it today) so it's not in the
# wait loop, but we still try to mount it below.
i=0
while { [ ! -b /dev/mapper/$P_SYSTEM ] || [ ! -b /dev/mapper/$P_VENDOR ] \
        || [ ! -b /dev/mapper/$P_SYS_PROD ]; } && [ "$i" -lt 50 ]; do
    sleep 0.1
    i=$((i + 1))
done
[ -b /dev/mapper/$P_SYSTEM ]   || rescue "$P_SYSTEM never appeared"
[ -b /dev/mapper/$P_VENDOR ]   || rescue "$P_VENDOR never appeared"
[ -b /dev/mapper/$P_SYS_PROD ] || rescue "$P_SYS_PROD never appeared"

# ---------------------------------------------------------------------------
# Stage 3 — mount OHOS system_a + vendor_a + sys_prod_a + chip_prod_a
# read-only into /root.  Note we trust the mount return code rather than
# `mountpoint -q`: the latter is unreliable in this initramfs (it
# misclassifies bind/move mounts).
#
# sys_prod must be mounted here (NOT via OHOS fstab) because OHOS init's
# InitLoadParamFiles() scans /sys_prod/etc/param/ before pre-init's
# `mount_fstab_sp` runs.  Mounting here makes hybris_native.para visible
# to the initial param scan, so persist.hdc.mode.usb=enable and
# const.security.developermode.state=true are set without a separate
# `setparam` workaround in z_hdcd_autostart.cfg.
# ---------------------------------------------------------------------------
mount -t ext4 -o ro /dev/mapper/$P_SYSTEM /root || rescue "mount $P_SYSTEM failed"

# ---------------------------------------------------------------------------
# Stage 3a — Bug 8.18 sandbox-perm fix.
#
# OHOS upstream's `appdata_sandbox_fixer.py` install path lands
# /system/etc/sandbox/appdata-sandbox{,-isolated}.json at mode 0640
# root:root.  In production OHOS images, fs_config rewrites this to
# 0644 before the system image is packed.  Our OHOS build pipeline
# preserves the upstream 0640 — and that breaks every spawn that
# isn't running as root (nwebspawn / appspawn for nweb render).
#
# We can't fix this from `init.x23.cfg` because /system is RO once
# OHOS init runs.  Easiest one-shot fix is here: briefly remount
# system_a rw, chmod, remount ro before the chroot.  Remounting
# read-write is safe at this point because OHOS hasn't started yet.
#
# See native_boot_plan/phase_n8_graphics_native.md (Bug 8.18 port).
# ---------------------------------------------------------------------------
if mount -o remount,rw /root 2>/dev/null; then
    # /android must exist on disk before OHOS init takes over — it is
    # the mount point for halium_system_a (Stage 3b).  Its system/,
    # vendor/, data/ etc. sub-trees come from that partition once
    # mounted, so only the top-level dir is pre-created here.
    mkdir -p /root/android /root/apex /root/storage 2>/dev/null
    chmod 0755 /root/android /root/apex /root/storage 2>/dev/null

    # Bug 8.18 — sandbox configs ship at 0640 from upstream;
    # nwebspawn (uid 3081) needs 0644 to load them.
    chmod 0644 /root/system/etc/sandbox/appdata-sandbox.json          2>/dev/null
    chmod 0644 /root/system/etc/sandbox/appdata-sandbox-isolated.json 2>/dev/null

    mount -o remount,ro /root 2>/dev/null || \
        echo "[init-chainload] remount ro failed (non-fatal)"
else
    echo "[init-chainload] remount rw for /android mkdir + sandbox chmod failed (non-fatal)"
fi
[ -d /root/vendor ] || mkdir -p /root/vendor 2>/dev/null
mount -t ext4 -o ro /dev/mapper/$P_VENDOR /root/vendor || rescue "mount $P_VENDOR failed"
[ -d /root/sys_prod ] || mkdir -p /root/sys_prod 2>/dev/null
mount -t ext4 -o ro /dev/mapper/$P_SYS_PROD /root/sys_prod || rescue "mount $P_SYS_PROD failed"
[ -d /root/chip_prod ] || mkdir -p /root/chip_prod 2>/dev/null
mount -t ext4 -o ro /dev/mapper/$P_CHIP_PROD /root/chip_prod 2>/dev/null \
    || echo "[init-chainload] mount $P_CHIP_PROD failed (non-fatal)"

# ---------------------------------------------------------------------------
# Stage 3b — mount Halium system + vendor when their partitions are
# present in super.  Optional: a graphics-disabled native build skips
# the Halium blobs (utils/host/pull-halium-blobs.sh not run), so
# build_super_img.sh leaves them out and the /dev/mapper entries never
# appear.  Both mounts are non-fatal — OHOS still boots without them,
# you just don't get the libhybris HAL stack.  /root/android was
# created above (Stage 3a) during the brief remount-rw window.
# ---------------------------------------------------------------------------
# Filesystem probe for the Halium blob mounts: X23 blobs are ext4; the
# ansuz stock vendor/vendor_dlkm/system_dlkm are EROFS (Android 14 MTK
# default).  Try ext4 first (preserves X23 behavior exactly), then erofs.
mount_ro_probe() {
    mount -t ext4  -o ro "$1" "$2" 2>/dev/null && return 0
    mount -t erofs -o ro "$1" "$2" 2>/dev/null && return 0
    return 1
}

if [ -b /dev/mapper/$P_HSYSTEM ] && [ -b /dev/mapper/$P_HVENDOR ]; then
    # halium_system_a is a dynamic-partition image with a Halium-style
    # FHS at its root (acct/, apex/, bin/, system/, vendor/, etc.).
    # The actual Android `/system` content (lib64/, bin/, …) lives in
    # the inner system/ subdir.  Mounting the partition at /android
    # satisfies both consumers from a single mount:
    #   - libhybris (in OHOS NS) hardcodes /android/system/lib64 etc.;
    #     the partition's inner system/ lands exactly at /android/system.
    #   - androidd (in its Halium NS) pivots into /android so Halium
    #     init finds itself at /system/bin/init (the inner system/
    #     becomes /system after pivot).
    mount_ro_probe /dev/mapper/$P_HSYSTEM /root/android \
        || echo "[init-chainload] mount $P_HSYSTEM failed (non-fatal)"
    # halium_vendor_a overmounts the partition's own /vendor dir, so the
    # Halium MTK HALs are visible at /android/vendor (OHOS PoV) and at
    # /vendor after androidd's pivot.
    mount_ro_probe /dev/mapper/$P_HVENDOR /root/android/vendor \
        || echo "[init-chainload] mount $P_HVENDOR failed (non-fatal)"
    # ansuz: the stock vendor keeps most driver modules (Mali GPU stack,
    # WiFi, camera…) in dedicated dlkm dynamic partitions; Android's
    # /vendor/lib/modules symlinks resolve into /vendor_dlkm.  Mount
    # them so androidd's Halium NS (and OHOS-side module loaders) see
    # the full module set.  Mount points exist in the android-rootfs.
    if [ -b /dev/mapper/$P_HVENDOR_DLKM ]; then
        mount_ro_probe /dev/mapper/$P_HVENDOR_DLKM /root/android/vendor_dlkm \
            || echo "[init-chainload] mount $P_HVENDOR_DLKM failed (non-fatal)"
    fi
    if [ -n "$P_HSYSTEM_DLKM" ] && [ -b /dev/mapper/$P_HSYSTEM_DLKM ]; then
        mount_ro_probe /dev/mapper/$P_HSYSTEM_DLKM /root/android/system_dlkm \
            || echo "[init-chainload] mount $P_HSYSTEM_DLKM failed (non-fatal)"
    fi
    # libhybris's bionic loader pulls libc.so etc. from /apex/com.android.runtime/
    # (the Android APEX path).  Without it composer_host SIGSEGVs early in its
    # first Android-namespace dlopen (libc.so not found / NULL compat symbols).
    #   - Halium 12 (X23): system/apex holds FLATTENED apex dirs — bind it.
    #   - Halium 14 (ansuz): system/apex holds PACKED .apex files (useless as
    #     paths), so build_super_img.sh ships a halium_apex_a partition with
    #     the extracted runtime + vndk.v34 payload trees — mount that instead.
    if [ -b /dev/mapper/$P_HAPEX ]; then
        mount_ro_probe /dev/mapper/$P_HAPEX /root/apex \
            || echo "[init-chainload] mount $P_HAPEX failed"
    elif [ -d /root/android/system/apex ]; then
        mount --bind /root/android/system/apex /root/apex 2>/dev/null \
            || echo "[init-chainload] bind /android/system/apex→/apex failed"
    fi

    # Expose the Android gralloc/EGL HAL dirs at OHOS-side /vendor/lib64/{hw,egl}.
    # Android's libui GraphicBufferMapper (used by allocator_host's libhybris
    # gralloc bridge) loads the passthrough mapper from a HARDCODED
    # /vendor/lib64/hw/android.hardware.graphics.mapper@4.0-impl*.so and does
    # an access() existence check on that literal path *before* dlopen.
    # libhybris remaps the dlopen to /android/vendor/... but does NOT hook
    # access(), so without the path physically existing the check fails,
    # GraphicBufferMapper finds no Gralloc4/3/2 mapper and LOG_ALWAYS_FATAL
    # aborts allocator_host (SIGABRT in GraphicBufferMapper ctor) — every
    # render_service AllocMem then fails with "allocator_service not found"
    # and nothing reaches the panel.  The LXC build solved this with
    # lxc.mount.entry binds of /vendor/lib64/{hw,egl}; native boot needs the
    # equivalent.  Only these two SUBDIRS are bound (not all of
    # /vendor/lib64) so Android libs don't poison OHOS's own vendor linker
    # namespace — same containment the LXC config relies on.
    mount -o remount,rw /root/vendor 2>/dev/null && {
        mkdir -p /root/vendor/lib64/hw /root/vendor/lib64/egl 2>/dev/null
        mount -o remount,ro /root/vendor 2>/dev/null
    }
    if [ -d /root/vendor/lib64/hw ] && [ -d /root/android/vendor/lib64/hw ]; then
        mount --bind /root/android/vendor/lib64/hw /root/vendor/lib64/hw 2>/dev/null \
            || echo "[init-chainload] bind vendor/lib64/hw failed"
    fi
    if [ -d /root/vendor/lib64/egl ] && [ -d /root/android/vendor/lib64/egl ]; then
        mount --bind /root/android/vendor/lib64/egl /root/vendor/lib64/egl 2>/dev/null \
            || echo "[init-chainload] bind vendor/lib64/egl failed"
    fi
else
    echo "[init-chainload] $P_HSYSTEM / $P_HVENDOR absent — graphics disabled"
fi

[ -x /root/system/bin/init ] || rescue "/root/system/bin/init missing — wrong partition?"

# ---------------------------------------------------------------------------
# Stage 4 — pre-populate /root/dev/disk/by-partlabel/ so OHOS init's
# fstab entries that reference partitions by name (userdata, misc,
# persist, …) resolve without waiting on a ueventd it can't usefully
# consume here.
# ---------------------------------------------------------------------------
mkdir -p /root/dev/disk/by-partlabel
for ueventf in /sys/class/block/*/uevent; do
    partname="$(grep '^PARTNAME=' "$ueventf" 2>/dev/null | cut -d= -f2)"
    devname="$(grep  '^DEVNAME='  "$ueventf" 2>/dev/null | cut -d= -f2)"
    [ -n "$partname" ] && [ -n "$devname" ] && \
        ln -sf "/dev/$devname" "/root/dev/disk/by-partlabel/$partname"
done

# ---------------------------------------------------------------------------
# Stage 4b — pre-mount tmpfs + selinuxfs that OHOS init's FirstStageMain
# would normally set up via MountBasicFs() (base/startup/init/services/
# init/standard/device.c).  We exec'd into second_stage, so FirstStageMain
# never ran — without these, /mnt and /storage stay on the RO root FS,
# `mkdir /mnt/sandbox` (appspawn.cfg boot job) fails, and every app spawn
# bind-mount under /mnt/sandbox/<userId>/<bundleName>/ hits ENOENT.  The
# launcher then crash-loops in appspawn's DoAppSandboxMountOnce and OHOS
# never paints over the LK splash.
#
# selinuxfs at /sys/fs/selinux — kernel cmdline `lsm=selinux` (set in
# build_boot_img_chainload.sh) registers SELinux but does NOT auto-mount
# selinuxfs.  We mount it on chainload-side /sys, and again on /root/sys
# after the (non-recursive) Stage 5 bind, where OHOS init's
# loadSelinuxPolicy needs it.  The Halium NS gets its own selinuxfs
# mount via androidd.c::child_main (since androidd makes a fresh sysfs
# mount for the Halium NS, that path isn't shared with the OHOS view).
# ---------------------------------------------------------------------------
mount -t tmpfs -o nosuid,mode=0755 tmpfs /root/mnt       2>/dev/null \
    || echo "[init-chainload] mount tmpfs /mnt failed (non-fatal)"
mount --make-slave /root/mnt 2>/dev/null
mkdir /root/mnt/data 2>/dev/null
mount -t tmpfs -o nosuid,mode=0755 tmpfs /root/mnt/data  2>/dev/null \
    || echo "[init-chainload] mount tmpfs /mnt/data failed (non-fatal)"
mount --make-shared /root/mnt/data 2>/dev/null
mount -t tmpfs -o nosuid,noexec,nodev,mode=0755 tmpfs /root/storage 2>/dev/null \
    || echo "[init-chainload] mount tmpfs /storage failed (non-fatal)"

# Stash the vendor_boot kernel modules into an OHOS-visible tmpfs.  The
# chainload's /lib/modules lives in the initramfs and is unreachable
# after the chroot; OHOS-side code that needs to insmod modules
# post-boot (the Mali GPU stack — see Stage 1 skip) loads them from
# here.  /root/mnt is a tmpfs we just mounted, visible as /mnt in OHOS.
mkdir /root/mnt/kmodules 2>/dev/null
cp -a /lib/modules/. /root/mnt/kmodules/ 2>/dev/null \
    && echo "[init-chainload] stashed kernel modules in /mnt/kmodules" \
    || echo "[init-chainload] stash kmodules failed (non-fatal)"

# ansuz: the Halium container's init loads vendor_dlkm with Android's
# modprobe, which follows modules.dep.  Newer VollaOS firmware (UT firmware
# tarball v4+) builds some modules the Halium GKI kernel has built in, e.g.
# rfkill, and its modules.dep makes cfg80211 / mac80211 / wlan_drv_gen4m depend
# on /system/lib/modules/rfkill.ko.  Loading that .ko fails ("exports
# duplicate symbol rfkill_alloc (owned by kernel)"), modprobe gives up on
# everything that depends on it, and there is no WiFi.  Drop dependencies on
# modules built into the running kernel (a /sys/module entry without
# initstate) from a copy of modules.dep and bind it over the original.
# Older firmware has no such dependencies, so this leaves it untouched.
# The kernel only creates /sys/module/<name> for a built-in that has
# parameters (rfkill does); the ramdisk carries no modules.builtin to do
# better, so a parameterless built-in would still need adding here.
DLKM_DEP=/root/android/vendor_dlkm/lib/modules/modules.dep
DLKM_SED=/root/mnt/.halium-modules.dep.sed
if [ -f "$DLKM_DEP" ]; then
    : > "$DLKM_SED"
    dropped=
    for m in /sys/module/*; do
        [ -e "$m/initstate" ] && continue          # loadable module
        n=${m##*/}
        case "$n" in *_*) alt=$(echo "$n" | sed 's/_/-/g') ;; *) alt= ;; esac
        for ko in "$n" $alt; do
            if [ -f "/root/android/system_dlkm/lib/modules/$ko.ko" ] \
               || [ -f "/root/android/vendor_dlkm/lib/modules/$ko.ko" ]; then
                echo "s@ [^ ]*/$ko\\.ko@@g" >> "$DLKM_SED"
                dropped="$dropped $ko"
            fi
        done
    done
    if [ -s "$DLKM_SED" ]; then
        sed -f "$DLKM_SED" "$DLKM_DEP" > /root/mnt/.halium-modules.dep \
            && mount --bind /root/mnt/.halium-modules.dep "$DLKM_DEP" \
            && echo "[init-chainload] modules.dep: dropped deps on built-ins:$dropped" \
            || echo "[init-chainload] modules.dep rewrite failed (non-fatal)"
    fi
fi

mount -t selinuxfs none /sys/fs/selinux 2>/dev/null \
    || echo "[init-chainload] mount selinuxfs failed — was lsm=selinux in cmdline?"

# ---------------------------------------------------------------------------
# Stage 5 — bind-mount /proc /sys /dev into the chroot.
# CRITICAL: use `-o bind`, NOT `-o move`.  On this kernel `mount -o move`
# returns success but leaves the destination inaccessible from the
# chrooted child (verified empirically with a static-linked test init).
# ---------------------------------------------------------------------------
mount -o bind /proc /root/proc
mount -o bind /sys  /root/sys
mount -o bind /dev  /root/dev

# The /sys bind is not recursive, so the selinuxfs mounted on the chainload
# /sys above does not show through it: mount one in the OHOS view too.
# OHOS init's loadSelinuxPolicy (second stage, which we exec straight into)
# writes the policy to /sys/fs/selinux/load and does not mount it itself.
mount -t selinuxfs none /root/sys/fs/selinux 2>/dev/null \
    || echo "[init-chainload] mount OHOS-side selinuxfs failed"

# ---------------------------------------------------------------------------
# Stage 5b — hand the bootloader serial to OHOS init as ohos.boot.sn.
# OHOS derives the device UDID (const.product.devUdid) from ohos.boot.sn,
# which it only takes from /proc/cmdline or an eMMC cid — neither exists
# here (UFS, and LK passes the serial as androidboot.serialno in
# bootconfig on ansuz / cmdline on the X23).  Without a UDID softbus never
# enables networking, so no distributed feature (device discovery,
# pairing, KV sync, cross-device abilities) works.  Shadow the chroot's
# /proc/cmdline with a copy that carries the serial.
# ---------------------------------------------------------------------------
if ! grep -q 'ohos.boot.sn=' /proc/cmdline; then
    serial=$(sed -n 's/^androidboot\.serialno = "\(.*\)"$/\1/p' /proc/bootconfig 2>/dev/null)
    [ -n "$serial" ] || \
        serial=$(sed -n 's/.*androidboot\.serialno=\([^ ]*\).*/\1/p' /proc/cmdline)
    if [ -n "$serial" ]; then
        # Prepend: init's tokenizer keeps the file's trailing newline in
        # the LAST value, and a value with '\n' is rejected by WriteParam.
        echo "ohos.boot.sn=$serial $(cat /proc/cmdline)" > /dev/.ohos-cmdline
        mount -o bind,ro /dev/.ohos-cmdline /root/proc/cmdline \
            && echo "[init-chainload] ohos.boot.sn=$serial" \
            || echo "[init-chainload] cmdline shadow failed — no UDID (non-fatal)"
    else
        echo "[init-chainload] no androidboot.serialno — no UDID (non-fatal)"
    fi
fi

# ---------------------------------------------------------------------------
# Stage 6 — exec OHOS init.  PID 1 is preserved by exec.
#
# Use `chroot`, not busybox `switch_root`.  switch_root deletes the old
# root and gets fussy about what's still mounted; chroot just changes
# the path anchor for the exec'd process.
#
# OHOS_NATIVE_BOOT=1 tells OHOS init's DoMkSandbox to skip pivot_root.
# Without that env var, the unshare()+pivot_root+umount2 sequence inside
# a chrooted PID 1 leaves init's fs_struct dangling and every subsequent
# fork+exec from init fails silently — see
# base/startup/init/services/init/standard/init_cmds.c:DoMkSandbox.
# ---------------------------------------------------------------------------
echo "[init-chainload] handing off to OHOS init"

# bluejay: keep OHOS's kmsg traffic off the 115200 Bd UART console.  OHOS
# init and its services write every INFO line to /dev/kmsg (<6>); at this
# baud rate the console falls behind, and the CPU that holds the console
# lock prints the backlog with interrupts off.  The first install died that
# way: a sysrq-l dump on top of the backlog kept CPU0 printing for 15 s
# and the gs101 hard-lockup detector panicked.  Console level 4 prints
# only errors (OHOS init's <3>) and worse; oopses and panics switch the
# console to verbose themselves, and dmesg keeps everything.
# `oniro.uart_verbose` on the cmdline keeps the full console.
if [ "$HYBRIS_DEVICE" = "bluejay" ] && ! grep -qw 'oniro.uart_verbose' /proc/cmdline; then
    echo 4 > /proc/sys/kernel/printk
fi
exec env OHOS_NATIVE_BOOT=1 chroot /root /system/bin/init --second-stage

# Fallthrough — should never reach.
rescue "exec of OHOS init failed"
