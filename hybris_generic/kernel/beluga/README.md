# Oppo Watch 41 mm (`beluga`, OW19W6, APQ8009W)

32-bit OpenHarmony (`hybris_watch`, armv7) on the stock Android 9 vendor.
State (2026-12-28):

| Works | Not working or not tried |
|---|---|
| Display, touch, both buttons | Sound and microphone |
| WiFi, pairing with a phone over WiFi | Bluetooth |
| Steps, heart rate, compass | GNSS, NFC |
| Vibration, battery and charging state | Deep sleep: the CPU stays on |
| Updates of apps and of `recovery` over `hdc` | Raise to wake, not tried on a wrist yet |

A kernel crash leaves the watch in USB mode 05c6:900e, where the log can be
read from RAM.

| Partition | Content |
|---|---|
| `recovery` | our boot image: Linux 4.9.112 + `init-beluga.sh` |
| `userdata` | ext4 with OpenHarmony in `/ohos/{root,vendor,sys_prod,chip_prod,data}` |
| `system`, `vendor`, `modem`, `persist` | stock, mounted read-only |

## Build

1. Kernel and modules: `build_kernel.sh` fetches the sources that AsteroidOS's
   `linux-beluga` recipe uses (4.9.112), applies its patches and
   `patches/0001-beluga-openharmony.patch` (access token driver, token fields
   in binder, touch, display hand-over, buttons, restart) and builds with
   `beluga_defconfig`. In the build container:

   ```bash
   K=device/board/oniro/hybris_generic/kernel/beluga
   bash $K/build_kernel.sh out/beluga-kernel \
       prebuilts/gcc/linux-x86/arm/gcc-linaro-7.5.0-arm-linux-gnueabi/bin/arm-linux-gnueabi-
   ```

2. The Oniro HAP set, then the product (its output is in `out/hybris_watch`):

   ```bash
   bash vendor/oniro/oniro-haps/build-oniro-haps.sh
   ./build.sh --product-name hybris_watch --device-type wearable --ccache \
       --gn-args "oniro_install_custom_haps=true ace_engine_feature_enable_digital_crown=true"
   ```

3. Android 9 compat libraries (libhwc2_compat_layer, init): AsteroidOS's
   `hybris-p-msm8909w.tar.gz`, sha256 `d7d91700...4f4dfed3`.
4. `build_boot_img.sh`, with a static ARM busybox, then
   `build_userdata_img.sh`, which drops what a 900 MB watch does not need
   (`trim_watch.py`).

The keyboard is not in the image: install
[oniro-watch-keyboard](https://github.com/frankplus/oniro-watch-keyboard) and
set `persist.sys.default_ime`. The permission dialog for a watch is in the
[permission manager fork](https://github.com/frankplus/applications_permission_manager), to install as an
update; the stock one shows no dialog on a watch.

## Flash

`flash.sh` writes only `recovery` and `userdata`, checks the product and the
lock state, and does nothing without `--yes-erase-userdata`. Unlocking and
flashing both erase the watch. **Never relock it with this installed.**

Before the first unlock, pair the watch with Wear OS once and walk a few
steps: AsteroidOS says the step counter stays dead without it.

From a running OpenHarmony, `param set ohos.startup.powerctrl reboot,recovery`
restarts into OpenHarmony again. The patched kernel does this for every plain
restart too. After a power-off the bootloader still starts the stock system.

To start OpenHarmony, choose "Recovery mode" in the bootloader menu (top
button selects, bottom button starts). A normal start still runs the stock
`boot`, which cannot mount our ext4 `userdata`. Once the port is worth
keeping, flash the same image to `boot`, as AsteroidOS's permanent install
does.

## Notes

* Android 9's init takes `INIT_STARTED_AT` and `INIT_SELINUX_TOOK` from the
  first stage we skip, and crashes without them: `androidd` sets both.
  AsteroidOS's init build does not read `/vendor/etc/init`, so `init.rc`
  imports `hals.rc` by name.
* 32-bit Android uses 32-bit `time_t`, musl 64-bit: a `struct stat` or
  `struct timespec` must be converted before it reaches Android code
  (`TIME32()` and `FROM_BIONIC_TIMESPEC()` in libhybris `hooks.c`).
* No binderfs in 4.9: OpenHarmony uses `/dev/ohos_binder`, Android keeps
  `/dev/binder`; `init.beluga.cfg` links both under `/dev/binderfs`.
* OpenHarmony sits in directories, not loop images: loop devices cache
  every page twice.
* The guest runs only the services in `android/hals.rc`; there is no
  `ueventd` in it, `androidd` copies the device nodes.
* Firmware: `/fw` holds links to both firmware directories and resolves from
  the ramdisk, OpenHarmony and the guest.
* A failure in the ramdisk opens telnet on 10.15.19.82 over USB (NCM).
* Screen: the MDP3 driver keeps the boot logo's 3-byte format after the
  hand-over, which shows a striped picture; the patch reloads the format. The
  Adreno 304 leaves edges of earlier frames with partial redraw, so
  `rosen.uni.partialrender.enabled` is 0.
* Touch: OpenHarmony wants `BTN_TOUCH` and `INPUT_PROP_DIRECT`, which the
  stock cyttsp5 driver does not advertise.
* Buttons: `gpio_keys` has the power key and `lift_wrist` (F11, not a button).
  The second button is `qpnp_pon` with `KEY_STEM_1`, unknown to OpenHarmony; it
  is `KEY_HOMEPAGE` now and opens the app list.
* CPU: the kernel starts with the `performance` governor; `init.beluga.cfg`
  selects `schedutil` once the boot has completed.
* Services trimmed from the product leave clients that ask for them for ever:
  look for a repeating `LoadSystemAbility ... not supported` in the log.
* WiFi: the prima driver changes the MAC address only in Linux, not in the
  chip, so a random address loses every handshake message. The product sets
  `wifi_feature_with_local_random_mac = false`.
* Interface: `WatchSceneBoard.hap` (SceneBoard fork, `product/watch`). A watch
  flashed with the older four haps refuses it ("install entry already exist"):
  flash a new userdata image, or build it under the old module name.
* `/patch` in the boot image may hold files that the flashed system lacks; the
  ramdisk adds an empty file to mount them over.
