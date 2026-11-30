# kernel/gki-6.1 — OHOS changes for the GKI 6.1 phones

The Volla Phone Plinius (`kernel/ansuz`) and the Google Pixel 6a
(`kernel/bluejay`) run the same UBports `android14-6.1-halium` kernel
(GKI 6.1.145; the Pixel's pin is the Plinius pin plus one `halium.config`
commit). Both build scripts apply the OHOS changes from here with
`apply-ohos.sh KERNEL_SRC`, after the device port's own patches.

| File | Purpose |
|---|---|
| `apply-ohos.sh` | applies the five patches below in order and copies `openharmony.config` into `arch/arm64/configs/` |
| `config/openharmony.config` | stage-1 fragment: ACCESS_TOKENID, HILOG, HIEVENT, BINDER_SENDER_INFO, HMDFS |
| `patches/kernel-source/ohos-adaptation.patch` | all kernel changes (new drivers + binder token ioctls + wiring); regenerate with `git diff` from the kernel tree |
| `patches/kernel-source/hmdfs.patch` | `fs/hmdfs/` + two anchor hunks in `fs/Kconfig` / `fs/Makefile`; disjoint from `ohos-adaptation.patch`, which owns only `drivers/` + `include/` |
| `patches/kernel-source/ohos-fs-staged.patch` | stage 2 (2026-08-02): `fs/sharefs` (+compat header), `fs/epfs`, `fs/dec` (DEC MAC, from `common_modules/dec`) + `fs/Kconfig`/`fs/Makefile` anchors + one `security/selinux/hooks.c` SE_SBGENFS line for sharefs.  Diffed against a tree with the first two patches applied — must apply after them |
| `patches/kernel-source/ohos-dfx-staged.patch` | stage 2 (2026-08-02): `drivers/staging/{hisysevent,zerohung,hungtask,blackbox,ucollection}` (+compat headers), `include/dfx/`, `include/linux/blackbox*.h`, staging anchors, and the `kernel/hung_task.c` handoff hunks (which the X23 never carried — its hungtask is dead code) |
| `patches/kernel-source/ohos-usb-f-generic.patch` | `drivers/usb/gadget/function/{f_generic.c,u_generic.h}` from OHOS linux-6.6, ported to 6.1, + gadget Kconfig/Makefile anchors: the FunctionFS variant the HDF USB function DDK drives for MTP/PTP |

The KMI rules (never touch `task_struct`, no CRC change on a symbol a
stock module imports) are in [../ansuz/README.md](../ansuz/README.md).
Each device checks them against its own stock module manifest
(`ansuz/kmi/`, and the Pixel port repo's `kmi/stock-module-versions.tsv`).
