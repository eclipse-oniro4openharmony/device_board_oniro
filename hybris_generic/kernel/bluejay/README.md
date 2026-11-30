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
