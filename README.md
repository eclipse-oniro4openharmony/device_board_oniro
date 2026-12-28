# Oniro Board Support Packages

This repository contains Board Support Packages (BSPs) for devices supported by
the Oniro Project:

| Target | Device | Notes |
|--------|--------|-------|
| `emulator_x86_64` | QEMU virtual device | The **Oniro Emulator** for `x86_64` hosts (KVM on Linux, WHPX on Windows, HVF on Intel Macs). Best starting point for app and platform development. |
| `emulator_arm64` | QEMU virtual device | The **Oniro Emulator** for `arm64` hosts: Apple Silicon Macs (HVF) and arm64 Linux (KVM). |
| `emulator_watch_x86_64` | QEMU virtual device | The **Oniro Watch Emulator**: a round wearable with a crown and its own watch interface. See [Watch emulator](#-watch-emulator). |
| `hybris_generic` | Volla Phone X23, Volla Phone Plinius | Oniro booting **natively** on MediaTek hardware via libhybris. See [Volla phones](#oniro-on-volla-phones-hybris_generic-target). |
| `hybris_watch` | Oppo Watch 41 mm (`beluga`) | 32-bit watch build on the stock Android 9 vendor, at an early stage. See [its README](hybris_generic/kernel/beluga/README.md). |
| `emulator_watch_arm` | QEMU virtual device | The same 32-bit userspace in the emulator, to test the port without a watch. |

These BSPs enable developers to build and deploy Oniro on supported hardware.

---

## Oniro Emulator (emulator_x86_64 and emulator_arm64 targets)

Step-by-step instructions to **build and run the Oniro Emulator** from the
`OpenHarmony-7.0-Release` source.

The emulator comes in two builds of the same device, one per guest CPU
architecture. Pick the one your host runs with a hypervisor:

| Product | Guest | Runs accelerated on |
|---------|-------|---------------------|
| `emulator_x86_64` | x86_64 (QEMU `q35`) | Linux (KVM), Windows (WHPX), Intel Macs (HVF) |
| `emulator_arm64` | arm64 (QEMU `virt`) | Apple Silicon Macs (HVF), arm64 Linux (KVM) |

Either one also runs on the other kind of host under TCG (QEMU's CPU
emulation), several times slower. Their shared configuration lives in the
`emulator/` directories of this repo, `device/soc/oniro` and `vendor/oniro`;
`emulator_x86_64/` and `emulator_arm64/` only name the product.

### 📦 Prerequisites

- A Linux host with [Docker](https://docs.docker.com/engine/install/).
- For hardware acceleration, KVM (`/dev/kvm` present and accessible). Without
  it the emulator still runs under TCG, just slower.
- Enough free disk for the source tree, toolchains, and build output — budget
  ~150 GB.
- Have followed the [Quick Build Setup](https://docs.oniroproject.org/device-development/building-oniro/)
  guide to prepare your environment.

### ⬇️ Download the source

This document describes the `OpenHarmony-7.0-Release` branch — sync the manifest
branch that matches the branch of this repo you are reading.

```bash
repo init -u https://github.com/eclipse-oniro4openharmony/manifest.git \
     -b OpenHarmony-7.0-Release -m oniro.xml --no-repo-verify
repo sync -c
repo forall -c 'git lfs pull'
```

### 🐳 Set up the build container

The build runs inside the OpenHarmony build container. The upstream
`docker_oh_standard:3.2` image is missing a few host tools that a *cold* build
needs — autotools (for `third_party/libnl`) and `cmake` (for
`third_party/libtiff`) — so this repo ships a Dockerfile that adds them on top
of the upstream image:

```bash
# Build the image once (see device/board/oniro/docker/Dockerfile for the
# exact package list).
sudo docker build -t oniro-oh-standard:3.2 device/board/oniro/docker

# Start a long-lived container with the source tree mounted at the workdir.
# Mounting a persistent ccache dir makes rebuilds dramatically faster, and
# mounting the prebuilts *download cache* (the tree's sibling directory, where
# build/prebuilts_download.sh keeps its ~10 GB of tarballs) means a new
# container does not re-download them.
sudo docker run -d -it --name oniro-build \
     -w /home/openharmony \
     -v "$PWD":/home/openharmony/workdir \
     -v "$HOME/.ccache":/root/.ccache \
     -v "$(dirname "$PWD")/openharmony_prebuilts":/home/openharmony/openharmony_prebuilts \
     oniro-oh-standard:3.2 /bin/bash
```

> The commands below are shown as `docker exec` into that container. You can
> equally `docker exec -it oniro-build bash` and run them interactively from
> `/home/openharmony/workdir`.

### 📥 Download the prebuilt toolchains

Once per fresh tree, inside the container — a freshly synced tree has no
`prebuilts/`, and `build.sh` does not fetch it (it stops with
*"Please execute the build/prebuilts_download.sh"*):

```bash
sudo docker exec -u root -w /home/openharmony/workdir oniro-build \
     ./build/prebuilts_download.sh          # --disable-rich for plain output
```

### 🩹 Apply source patches

The build requires the shared Oniro patch series applied to several
subsystems (build, selinux_adapter, mindspore, storage_service, bms, …).
The same series also carries the `hybris_generic` adaptations, so one
patched tree builds every Oniro product. Apply it once per fresh tree:

```bash
bash device/board/oniro/system_patch/do_patch.sh
```

### 🌐 Fetch the x86_64 web engine (emulator_x86_64 only)

OpenHarmony ships the ArkWeb engine (`ArkWebCore.hap`) for arm and arm64
only. Without an x86_64 engine, the Browser and every in-app WebView stay
blank on the emulator. Fetch the SHA256-pinned x86_64 build once per tree
(~150 MB, on the host); gn stops with an error until it is in place:

```bash
bash device/board/oniro/emulator/utils/fetch-arkweb-core.sh
```

`emulator_arm64` uses the stock arm64 engine and skips this step.

It is a source build of the same Chromium M144 engine from the
OpenHarmony-TPC 7.0 branches, made by
[harmony-contrib/ohos-qemu](https://github.com/harmony-contrib/ohos-qemu)
and rehosted unchanged on a
[device_soc_oniro release](https://github.com/eclipse-oniro4openharmony/device_soc_oniro/releases/tag/arkwebcore-x86_64-7.0.0.40),
which lists the source pins.

### 🛠️ Build the images

```bash
sudo docker exec -u root -w /home/openharmony/workdir oniro-build \
     ./build.sh --product-name emulator_x86_64 --ccache    # or emulator_arm64
```

On success the image set is written to:

```
out/emulator_x86_64/packages/phone/images/     # out/emulator_arm64/... for arm64
```
(`system.img`, `vendor.img`, `userdata.img`, `updater.img`, the kernel —
`bzImage` for x86_64, `Image` for arm64 — `ramdisk.img`, and the `run.sh` /
`run.bat` launchers.)

The arm64 GPU driver (Mesa llvmpipe/virgl) is a prebuilt in
`device/soc/oniro/emulator/hardware/gpu/arm64`, like the x86_64 one;
`PROVENANCE.md` there says how it is built from source.

### 🔄 (Optional) Revert patches

```bash
bash device/board/oniro/system_patch/undo_patch.sh
```

### ▶️ Run the emulator

From the images directory:

```bash
cd out/emulator_x86_64/packages/phone/images     # or out/emulator_arm64/...

./run.sh              # Linux/macOS — graphical window
./run.sh --headless   # no window: VNC on :0 (TCP 5900) + telnet serial (4444)
.\run.bat             # Windows (x86_64 only)
```

`run.sh` tells the guest architecture from the kernel next to it (`bzImage`
or `Image`), starts `qemu-system-x86_64` or `qemu-system-aarch64`, and
picks the host's hypervisor: KVM on Linux, HVF on macOS, WHPX on Windows.
Where there is none for the guest (an arm64 guest on an x86_64 host, say) it
falls back to TCG and tells the guest to allow longer timeouts. `-a MODE`
(`kvm`, `hvf`, `whpx` or `tcg`) forces one. It switches to headless
automatically when no display is available (e.g. over SSH). Useful flags:
`-s N` (vCPUs), `-m SIZE` (RAM), `-r WxH` (resolution). Run
`./run.sh --help` for the full list.

The guest renders with the host's OpenGL (virgl), normally on the GPU, when it
can, and in software otherwise; `run.sh` prints which one it picked and why. The GPU needs a QEMU
built with virglrenderer (`virtio-gpu-gl-pci` in `qemu-system-x86_64 -device
help`; on Debian/Ubuntu install `qemu-system-modules-opengl`) and a working
OpenGL driver. Homebrew's QEMU has no virglrenderer, so macOS
renders in software. `--gpu off` (or `ONIRO_GPU=off`) forces software
rendering, `--gpu on` fails instead of falling back.

On an **Apple Silicon Mac**, install QEMU (`brew install qemu`) and run
`emulator_arm64`'s `./run.sh`: it runs under HVF at native speed. The
`x86_64` emulator also starts there, but under TCG.

Under TCG expect minutes, not seconds: the arm64 emulator on a 4-core x86_64
host takes 7-9 minutes to its first `bootevent.boot.completed` (about 5 on
later boots) and a few more before the lock screen is drawn. `run.sh` passes
the guest a timeout ratio (`ohos.boot.timeout_ratio`), which scales the
system's watchdogs and app-freeze detection so slow services are not killed.

> **Note:** the build writes the images as `root` when the container runs as
> root. If `run.sh` fails with `Could not reopen file: Permission denied`,
> take ownership of the images first: `sudo chown "$USER" *.img bzImage Image`.

### 🔌 Connect and verify

QEMU forwards the guest hdc port to the host on `127.0.0.1:55555`:

```bash
hdc tconn 127.0.0.1:55555
hdc shell "uname -a"
hdc shell "ps -A | wc -l"        # system processes up
```

Give it a minute to boot; the OHOS lockscreen then renders (SDL window, or over
VNC in headless mode).

### 🔊 Audio

The emulator's sound card plays through the host's speakers and records from
its default input. `run.sh` picks the host backend: CoreAudio on macOS,
DirectSound on Windows, and on Linux the desktop's PulseAudio or PipeWire
server (ALSA if neither is running). To choose one yourself, pass a QEMU
`-audiodev` driver:

```bash
./run.sh --audio pipewire               # or pa, alsa, sdl, coreaudio, dsound
./run.sh --audio wav,path=guest.wav     # record what the guest plays to a file
./run.sh --audio none                   # no host audio
```

### 🧭 Simulate sensors

The emulator has virtual sensors (accelerometer, gyroscope, magnetic field,
ambient light, barometer, proximity, humidity, ambient temperature). Each one
reads its value from a system parameter, so you can change it at any time:

```bash
hdc shell param get | grep emulator.sensor           # current values
hdc shell param set emulator.sensor.accelerometer "0 9.81 0"   # held upright
hdc shell param set emulator.sensor.proximity 0      # something near the screen
hdc shell param set emulator.sensor.ambient_light "20 0 0"     # dim room, lux
```

Values are floats in the order and units of the `@ohos.sensor` API. They reset
to the defaults in `device/soc/oniro/emulator/hardware/sensor/emulator_sensor.para`
(device lying flat, 300 lux, nothing near) at every boot.

### 📍 Simulate location

A simulated GNSS receiver reports the position in `emulator.gnss.location`
once location is switched on (Control Center > Location):

```bash
hdc shell param set emulator.gnss.location "48.8584 2.2945 35"   # lat lon [alt [speed [bearing [accuracy]]]]
hdc shell param set emulator.gnss.location ""                    # no fix
```

It starts in London (`device/soc/oniro/emulator/hardware/gnss/emulator_gnss.para`).

### 📶 Simulate cellular

The emulator has a simulated LTE modem with a SIM, on the "Oniro" network:
signal bars, outgoing calls (no audio) and SMS both ways. The host can change
the signal, deliver an SMS or ring the phone:

```bash
hdc shell param set emulator.modem.signal 2                       # 0-4 bars
hdc shell param set emulator.modem.sms "+447700900123 Hello"      # incoming SMS
hdc shell param set emulator.modem.call +447700900123             # incoming call
hdc shell param set emulator.modem.call hangup                    # caller hangs up
```

Mobile data is not offered; the network comes from ethernet or WiFi.

### 📷 Camera

The camera is the Linux `vivid` test driver: the Camera app previews and takes
photos of a test pattern with a live timestamp, at up to 1920x1080.

### 🛜 WiFi

`./run.sh --wifi` gives the guest WiFi instead of ethernet, as on a phone:
Settings > WLAN lists one open network, "VirtWifi", and joining it carries
the guest's traffic. The ethernet link then only carries hdc.

### 🗂️ Shared folder, /data size, several emulators

```bash
./run.sh --shared-dir ~/shared        # host folder at /mnt/host in the guest (hdc shell)
./run.sh --userdata-size 16G          # grow /data (never shrinks)
./run.sh --instance 1                 # a second emulator: own /data, hdc 127.0.0.1:55556
```

An instance keeps its `/data` in `instances/N` next to the images and uses HDC
port 55555+N, VNC display N and serial port 4444+N; delete the directory to
reset it. The shared folder needs a QEMU with 9p support (Linux, macOS).

### 📱 A phone around the screen, rotation

`./run.sh --display device` shows the guest in the shape of a phone, with its side
keys and a toolbar (back, home, screenshot, size, rotate). Rotating turns the
window and the virtual accelerometer, so apps that allow it, such as Photos,
switch to landscape. The window is a separate program,
[oniro-emulator-ui](https://github.com/frankplus/oniro-emulator-ui): release
archives include it for Linux and Windows; for your own build, put its `dist/`
beside the images as `ui/`. It gets the picture over VNC, which QEMU limits to
about 30 frames per second, so the plain window stays the default.

### ⌚ Watch emulator

`emulator_watch_x86_64` is a round 466x466 device of type `wearable`. Apps that
support wearables get their watch layout; the others keep their phone layout.
Its interface (faces, notifications, quick settings, app list, crown) is part
of the Oniro SceneBoard, so build it with the Oniro HAP set
(`vendor/oniro/oniro-haps`):

```bash
bash vendor/oniro/oniro-haps/build-oniro-haps.sh
sudo docker exec -u root -w /home/openharmony/workdir oniro-build \
     ./build.sh --product-name emulator_watch_x86_64 --device-type wearable --ccache \
     --gn-args "oniro_install_custom_haps=true ace_engine_feature_enable_digital_crown=true"
```

`run.sh` opens a watch: scroll or drag the crown to turn it, click it to press
it, and use the lower button for back. Without the program from
oniro-emulator-ui the same watch opens in a browser.

### 📦 Release archives

`emulator/utils/pack-release.sh PRODUCT OUT.zip [UI_DIR]` packs the images as
`oniro-app emulator install` expects them.

---

## Oniro on phones (hybris_generic target)

Oniro runs **natively** on two MediaTek Volla phones and the Google Pixel 6a —
the device boots straight into Oniro. A Halium boot image chain-loads directly into OHOS `init`, and a companion `androidd` process
runs the device's Android (Halium) HAL services in a child mount/PID namespace so
the OHOS graphics/HAL stack can reach the hardware through **libhybris**.

| Device | Codename | SoC | Halium / kernel | Chainload lives in |
|---|---|---|---|---|
| Volla Phone X23 | `vidofnir` | MT6789 (Helio G99) | Halium 12, 5.10 vendor kernel | `boot_a` (header v2) |
| Volla Phone Plinius / Plinius Plus | `ansuz` | MT6878 (Dimensity 7300) | Halium 14, android14-6.1 GKI | `init_boot_a` (header v4) |
| Google Pixel 6a | `bluejay` | Google Tensor (gs101) | Halium 16 on the stock Android 17 vendor, android14-6.1 GKI | `boot_b` (header v4) |

The Plinius Plus is the Plinius with 12 GB RAM, 256 GB storage and a pogo
connector on the back (a second USB port with charging, driven by
`mtk-pogo-usb.ko`); it runs the same `ansuz` image.

**One OHOS image set serves every device.** They are told apart at *runtime* by
`ohos.boot.hardware` (set from the per-device boot cmdline), which selects
`init.<device>.cfg` / `fstab.<device>` — there is no build-time device switch.

### 📋 Prerequisites

- The phone with an **unlocked bootloader**. On the Pixel 6a: enable OEM
  unlocking in Android's developer options, then `fastboot flashing unlock`.
  On the Plinius from VollaOS: enable
  Settings → System → Developer options → **OEM unlocking** first (otherwise LK
  answers `Prohibit unlock operation`), then `fastboot flashing unlock` and press
  **Volume Up** on the phone within ~5 s (the prompt times out to "no" and
  fastboot still prints OKAY; check `fastboot getvar unlocked`).
- **`fastboot`** (Android platform-tools) on whichever host the phone is plugged into.
- An OHOS source tree, build container and prebuilts — see
  [Set up the build container](#-set-up-the-build-container) and
  [Download the prebuilt toolchains](#-download-the-prebuilt-toolchains) above.
- **Host tools for the optional HAP step** (it runs outside the container):
  `hvigorw`, `ohpm`, `node`, `java`, `jq`, and an OpenHarmony SDK in
  `$OHOS_SDK_HOME` (default `~/setup-ohos-sdk/linux`). The
  [`oniro-app`](https://www.npmjs.com/package/@oniroproject/oniro-app) CLI
  installs both into those default locations:
  `oniro-app sdk install 6.1` and `oniro-app cmdtools install` (put the
  command-line tools' `bin/` on your `PATH`).
- Disk: ~180 GB for the whole flow. 
- **Halium blobs** for the device. They provide the Android HAL runtime; an
  OHOS-only image builds and boots without them, but has no graphics. All
  devices are served by the same fetcher, once per tree:

  ```bash
  bash device/board/oniro/hybris_generic/utils/host/pull-halium-blobs.sh -d x23
  bash device/board/oniro/hybris_generic/utils/host/pull-halium-blobs.sh -d ansuz
  bash device/board/oniro/hybris_generic/utils/host/pull-halium-blobs.sh -d bluejay
  ```

  The Pixel 6a takes its Halium image and the stock Android 17 vendor from the
  Ubuntu Touch port, [frankplus/google-bluejay](https://github.com/frankplus/google-bluejay),
  which `kernel/bluejay/build_kernel.sh` clones to `kernel/linux/google-bluejay`.
  Fetch its inputs once there (`tools/fetch-inputs.sh halium factory keyring`,
  then `tools/extract-stock-blobs.sh`); details in
  [kernel/bluejay/README.md](hybris_generic/kernel/bluejay/README.md).

  It pulls two upstream sources and lands the result in
  `hybris_generic/halium-blobs/` (X23) or `hybris_generic/halium-blobs/ansuz/`
  (Plinius: `halium_{system,vendor,vendor_dlkm,system_dlkm}_a.img` plus the
  pristine Halium boot chain in `ut-boot/`):

  | Source | Provides |
  |---|---|
  | Volla's ubports-installer **bootstrap zip** (`volla.tech/filedump`) | X23: the MediaTek `vendor` partition, extracted straight out of the stock `super.img`. Plinius: only its `dtbo.img`, which the kernel build checks the DTB against |
  | **UBports system-image** channel tarballs | `android-rootfs.img` (the Halium Android `/system`) and the pristine Halium boot chain; on the Plinius also the **firmware tarball**: `vendor`, `vendor_dlkm`, `system_dlkm` and the flashable firmware set in `halium-blobs/ansuz/firmware/` (dtbo, lk, preloader, modem, scp, tee, ...) |

  Downloads are ~1 GB per device and are cached under `halium-blobs/`
  (`--clean-downloads` deletes them afterwards). The pins are the constants at
  the top of each `pull_*` function — update them consciously.

### 🛠️ Build

Shared steps first (`do_patch.sh` runs host-side — `git am` needs your git identity;
without it the build stops with an unknown-product error, since the series is what
registers `hybris_generic`):

```bash
# once per fresh checkout
bash device/board/oniro/system_patch/do_patch.sh

# OPTIONAL, once — the Oniro distribution HAPs (app store, keyboard).
# Host-side; needs network and the SDK / command-line tools from the
# prerequisites above. Only needed when you opt the set into the image with
# the gn arg below: the binaries are not committed, so opting in without
# this step fails ninja on a missing prebuilt_etc `source`. Building them
# WITHOUT the gn arg is a no-op — the default image ships the stock HAP set.
bash vendor/oniro/oniro-haps/build-oniro-haps.sh

# OHOS rootfs: system / vendor / sys_prod / chip_prod.
# Append --gn-args "oniro_install_custom_haps=true" to install the HAP set
# built above (off by default: those apps carry licences of their own — the
# app store is GPL-3.0-or-later — so opting in makes you their distributor).
sudo docker exec -u root -w /home/openharmony/workdir oniro-build \
     ./build.sh --product-name hybris_generic --ccache

# the container builds as root — take back the dirs the host-side steps write to
sudo chown "$USER" out out/hybris_generic
```

Then the device-specific images (host-side; `build_kernel.sh` also clones the port
repo and downloads the Halium tools — `lpmake`, `mkbootimg` — the later steps need):

```bash
D=device/board/oniro/hybris_generic

# --- Volla X23 ---
bash $D/kernel/x23/build_kernel.sh
bash $D/utils/host/pull-halium-blobs.sh -d x23   # once
bash $D/kernel/x23/build_super_img.sh
bash $D/kernel/x23/build_boot_img_chainload.sh

# --- Volla Plinius ---
bash $D/kernel/ansuz/build_kernel.sh
bash $D/utils/host/pull-halium-blobs.sh -d ansuz # once
bash $D/kernel/ansuz/build_super_img.sh
bash $D/kernel/ansuz/build_init_boot_chainload.sh

# --- Google Pixel 6a ---
bash $D/kernel/bluejay/build_kernel.sh
bash $D/utils/host/pull-halium-blobs.sh -d bluejay # once
BRINGUP_TIMER=0 bash $D/kernel/bluejay/build_boot_img_chainload.sh
bash $D/kernel/bluejay/build_partition_imgs.sh
```

`BRINGUP_TIMER=0` builds the image to flash. Without it the boot image carries
a 600 s bring-up timer, meant for RAM boots during development: unless
`/data/local/tmp/.bringup-ok` exists by then, the phone reboots to fastboot.

Artifacts:

| Device | Images |
|---|---|
| X23 | `out/hybris_generic/{super.img, boot-chainload.img}`, `kernel/linux/volla-vidofnir/out/vendor_boot.img` |
| Plinius | `out/hybris_generic/{super.img, init_boot-chainload.img, vendor_boot-ohos.img}`, `kernel/linux/volla-ansuz/out/boot.img` |
| Pixel 6a | `out/hybris_generic/bluejay/boot-chainload.img`, the logical partition images in `out/hybris_generic/bluejay/partitions/` |

**Kernel notes.** The chainload runs the OHOS-patched kernel (staging drivers:
`access_tokenid`, `hilog`, `hievent`, binder token-id; the Plinius adds hmdfs,
sharefs, epfs and the DFX set). Its matching `vendor_boot` must always be flashed
with it, or the vendor modules fail to load with a vermagic mismatch. On the
Plinius, `vendor_boot-ohos.img` carries `ohos.boot.hardware=ansuz lsm=selinux` —
never flash it under Ubuntu Touch.

On the Plinius the Halium build tools clone the kernel source as a `--depth 1`
checkout of the `android14-6.1-halium` branch, which gets rebased and
force-pushed. `build_kernel.sh` therefore checks out its `KERNEL_SHA` (and the
port repo and build tools pins) by hash after cloning, so trees synced weeks
apart build the same kernel. The kernel, the port repo's `vendor_boot` module
overlay and the firmware pin in `pull-halium-blobs.sh` move together: the KMI
guard after the build diffs the new `Module.symvers` against
`kernel/ansuz/kmi/stock-module-versions.txt` and fails if any symbol the stock
MTK modules expect changed CRC. Regenerate that list with
`kernel/ansuz/kmi/gen-stock-module-versions.sh` whenever the blob or port repo
pins change.

On the Plinius the kernel modules come in one generation: the port repo's
`vendor_boot` overlay (pinned at 29554f8, VollaOS 20260828, which adds the
Plinius Plus' pogo driver) only loads against the `vendor_dlkm` of the same
firmware tarball, and the `dtbo` partition has to accept the base DTB, or LK
resets the phone before the kernel starts. The firmware partitions are not part
of `super`, so after a firmware pin change flash them once per phone with
`flash-native.sh --firmware` (below). `build_kernel.sh` restores the one DTB
label the old bootstrap v3 dtbo needs (`dtb_restore_labels.py`) and checks
offline that both the v3 and the firmware `dtbo` apply, so a phone that has
not had `--firmware` yet still boots.

### ⚡ Flash

Put the device into LK fastboot — from OHOS
`hdc shell "param set ohos.startup.powerctrl reboot,bootloader"`, or by hand: power
off, hold **Vol-Down + Power**, pick `fastboot`. Then flash every partition in one
pass (slot `_a`):

```bash
bash device/board/oniro/hybris_generic/utils/host/flash-native.sh -d x23     # or: -d ansuz
```

Plinius coming from VollaOS or Ubuntu Touch, or after a firmware pin bump: add
`--firmware` once, so the dtbo, LK/preloader and co-processor images match the
`vendor_dlkm` in `super` (`--wipe` too when coming from another OS: its `/data`
cannot be mounted by OHOS). A phone straight from VollaOS first needs the
bootstrap's `vbmeta` with verity off, the same step the UBports installer does:
`fastboot --disable-verity flash vbmeta_a vbmeta.img` (from the bootstrap zip).

```bash
bash device/board/oniro/hybris_generic/utils/host/flash-native.sh -d ansuz --firmware --wipe
```

The Pixel 6a is flashed from the bootloader's fastboot, and the script moves to
fastbootd for the logical partitions. It uses **slot b only** and keeps the
stock firmware (bootloader, modem, `vendor_b`, `vendor_dlkm_b`, `vendor_boot`,
`dtbo`, `vbmeta`). Never make slot a active or relock the bootloader. fastbootd
needs the stock `boot.img` in `boot_b`, so the script writes it first and
`--boot flash` puts the chainload image back at the end (without it, the phone
only boots OHOS through `fastboot boot`). The first time, from Android or
Ubuntu Touch, also wipe `/data` and `metadata`:

```bash
bash device/board/oniro/hybris_generic/utils/host/flash-native.sh -d bluejay --boot flash --wipe=userdata,metadata
```

Images built before November 2026 shipped an older CallUI signed with another
certificate, and BMS will not replace it on a kept `/data` ("install sign info
inconsistent"). The phone then keeps the old in-call screen, which cannot hang
up an answered incoming call. Flash once with `--wipe`, or move
`/system/app/com.ohos.callui` aside and back across two reboots, bumping
`const.product.software.version` in `/system/etc/param/ohos.para` each time, so
the OTA scan first uninstalls the old app and then installs the new one.

### 🔌 Verify

~60–70 s after reboot the phone enumerates over USB and answers hdc; the Oniro
lockscreen renders on the panel.

```bash
hdc list targets
hdc shell "uname -a"
```

### 🧩 Architecture

```
  MTK LK bootloader
        │  (loads the chainload image: boot_a on the X23, init_boot_a on the Plinius)
        ▼
  Linux kernel  +  Halium ramdisk   (ramdisk /init = init-chainload.sh)
        │  • modprobe vendor modules  • parse-android-dynparts → /dev/mapper/*
        │  • mount OHOS system_a at /root, Halium system at /root/android
        ▼
  exec env OHOS_NATIVE_BOOT=1 chroot /root /system/bin/init --second-stage
        │  (kernel keeps PID 1 across exec — OHOS init becomes PID 1)
        ▼
  OHOS userspace: samgr, hdf, render_service, launcher …
        └── androidd → clone() child NS → Halium /system/bin/init
                        → hwservicemanager, composer@2.x, gralloc@4.0 (Android HALs)
```

On the Volla phones a single custom `super` partition (LP-formatted) carries both worlds:
`system_a`, `vendor_a`, `sys_prod_a`, `chip_prod_a` (OHOS) plus `halium_system_a`
and `halium_vendor_a` (Android HAL runtime; the Plinius adds
`halium_vendor_dlkm_a` and `halium_system_dlkm_a`). Android's `hwbinder`/`vndbinder`
are shared between the OHOS root namespace and `androidd`'s Halium namespace — that
shared binder is the bridge over which libhybris-based OHOS services
(`composer_host`, `allocator_host`) call into the Halium HAL services. libhybris
loads the Android EGL/HWC2/gralloc `.so`s with an embedded bionic linker and remaps
`/system`, `/vendor` to `/android/…`.

The Pixel 6a keeps its stock `super`: OHOS (`ohos_system_b`, `ohos_vendor_b`,
`sys_prod_b`, `chip_prod_b`) and the Halium system (`halium_system_b`,
`halium_apex_b`) are added as logical partitions in the slot b group, next to
the stock `vendor_b` and `vendor_dlkm_b`, which androidd mounts for the
Android HALs.

### 📈 Status

On both phones the following work:

* Native boot, USB hdc, display and touch.
* WiFi.
* Audio, through the vendor's Android audio HAL.
* Sensors and the vibrator.
* Camera preview and stills.
* GNSS on the Plinius. On the X23 the engine runs and streams NMEA, but a fix
  has not been confirmed under open sky yet.

The Plinius also has its hardware keys, cellular (dual SIM, mobile data, SMS,
voice, call waiting / forwarding / barring), Bluetooth (scanning, pairing,
A2DP audio to a headset), the WiFi hotspot, USB tethering (RNDIS),
auto-brightness and charger-type reporting up. The X23's Halium 12
modem stack is not bridged yet, and neither is its Bluetooth (no BT kernel
driver is loaded). NFC and fingerprint are not enabled on any phone.

The Pixel 6a (bring-up, December 2026) has the display, touch, hardware keys,
WiFi, Bluetooth (pairing, headset audio), audio (speaker, microphone), the
cameras (preview, photos, video on the hardware H.264 encoder), sensors,
vibrator, GNSS, MTP and suspend working. The modem is not bridged yet: its
radio HAL is HIDL only.

---

## Contributing

Contributions to improve the board support packages are welcome. Please submit
a pull request with your proposed changes.

## License

This repository is distributed under the Apache 2.0 License.
