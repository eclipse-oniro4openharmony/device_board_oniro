# kernel/bluejay — Google Pixel 6a kernel and image builders

The Pixel 6a runs the UBports `android14-6.1-halium` GKI kernel (6.1.145)
with the stock Android 17 CP2A.260705.006 modules, exactly as the Ubuntu
Touch port [frankplus/google-bluejay](https://github.com/frankplus/google-bluejay)
does. That repo is the source of truth for the kernel, the Halium build
tools, its three kernel patches and the stock-module KMI manifest; it is
cloned at `kernel/linux/google-bluejay`. The OHOS kernel changes are the
ones the Plinius uses ([../gki-6.1/](../gki-6.1/README.md)). Plan:
`docs/hybris_generic/pixel6a_port_plan.md`.

| File | Purpose |
|---|---|
| `build_kernel.sh` | port repo, build tools and kernel at their pins → port patches → `../gki-6.1/apply-ohos.sh` → port `build.sh -k` → KMI gate (`tools/kmi-check.py` against `kmi/stock-module-versions.tsv`) → `kernel/linux/google-bluejay/out-ohos/` |
| `build_kernel.sh --baseline` | the same without the OHOS changes → `out-baseline/`. Its `boot.img` is the Ubuntu Touch image, the reference for the B1 gate |
| `build_boot_img_chainload.sh` | `out-ohos/boot.img` → `out/hybris_generic/bluejay/boot-chainload.img`: `/init` = `launcher/init-chainload.sh` (device `bluejay`, Halium init kept as `/init.halium`), `/bin/rebootbl` (`launcher/rebootbl.c`), cmdline = the port's without `systempart=` + `ohos.boot.hardware=bluejay lsm=selinux log_buf_len=4M oniro.bringup_timer=600` (`BRINGUP_TIMER=0` drops the timer), AVB hash footer for the 64 MiB `boot` |
| `build_partition_imgs.sh` | sparse images + `manifest` in `out/hybris_generic/bluejay/partitions/` for `ohos_system_b`, `ohos_vendor_b`, `sys_prod_b`, `chip_prod_b`, `halium_system_b` (from `utils/host/pull-halium-blobs.sh -d bluejay`) and `halium_apex_b` (flattened runtime, i18n, vndk.v34); checks the slot b budget of `super` |

## Install and boot

The stock firmware stays (slot b, `vendor_b`, `vendor_dlkm_b`,
`vendor_boot`, `dtbo`). `utils/host/flash-native.sh -d bluejay` works in
fastbootd: the stock `boot.img` goes to `boot_b` first (fastbootd runs from
its recovery path), the logical partitions are created and flashed one at
a time, and the chainload image is RAM-booted (`--boot ram`, the default
during bring-up) or flashed (`--boot flash`). `--help` lists the options;
`-n` prints the commands.

```bash
utils/host/pull-halium-blobs.sh -d bluejay
kernel/bluejay/build_kernel.sh
kernel/bluejay/build_boot_img_chainload.sh
# build hybris_generic, then
kernel/bluejay/build_partition_imgs.sh
utils/host/flash-native.sh -d bluejay --remote frankpi --delete-ut --wipe=userdata,metadata
```

With `boot_b` holding the stock image a plain reboot does not reach OHOS:
every boot is a RAM boot from the bootloader until our image is flashed.
The bring-up timer sends a boot that does not create
`/data/local/tmp/.bringup-ok` back to fastboot after 600 s, and a kernel
panic reboots after 10 s. On a fatal chainload error the Halium NCM rescue
comes up: telnet to 192.168.2.15 from the USB host.

Before the first build, fetch the inputs once:

```bash
cd kernel/linux/google-bluejay
tools/fetch-inputs.sh halium factory keyring
tools/extract-stock-blobs.sh
```

`boot.img` from either mode is the port's: our kernel, the Halium
initramfs and the Ubuntu Touch cmdline. Use it only for RAM boots of
Ubuntu Touch (`fastboot boot`) to check the kernel; the OHOS boot image
comes from the B2 builder.

## KMI

The rules are the Plinius ones ([../ansuz/README.md](../ansuz/README.md)).
The first OHOS build (2026-11-30) checked 318 stock modules: 0 missing
symbols, 0 CRC mismatches. Against the baseline only
`binder_alloc_copy_from_buffer` and `__traceiter_binder_transaction_received`
change CRC, and no Pixel module imports either.
