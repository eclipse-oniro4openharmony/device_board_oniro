# Volla Tablet (mimir) kernel patches

All modifications to the Volla Tablet (MT8781) kernel build live here and
in `../config/`. `../build_kernel.sh` is their **single owner** — it
applies everything in this directory during the build. A clean
`bash build_kernel.sh` from a fresh checkout reproduces the kernel.

`system_patch/` deliberately does **not** touch the kernel: the kernel-port
repo and the MT8781 source are not OHOS-checkout repos (one is cloned, the
other downloaded, both by `build_kernel.sh`), so `system_patch/do_patch.sh`
— which `git am`s into existing checkout repos — cannot manage them.

## Two target trees

| Subdir | Target tree | When it exists |
|---|---|---|
| `port-repo/` | the `volla-mimir` kernel-port repo (`kernel/linux/volla-mimir/`) | cloned by `build_kernel.sh` (git) |
| `kernel-source/` | the MT8781 kernel source (`…/downloads/android_kernel_volla_mt8781`) | downloaded by the Halium build, then copied to a fresh temp tree per build |

`../config/openharmony.config` is the kernel defconfig fragment, copied
into the source as `arch/arm64/configs/openharmony.config`.

## port-repo/

Applied to `$KERNEL_TREE` with `patch -N` (the repo persists between
builds, so `-N` no-ops cleanly when already applied).

| Patch | Patches | Why |
|---|---|---|
| `deviceinfo.patch` | `deviceinfo` | adds `openharmony.config` to the defconfig list + OHOS kernel cmdline params |
| `build-tools.patch` | `build/` (Halium build tools) | widens `ALLOWED_HOST_TOOLS`; `python2` → `python` |
| `libufdt.patch` | `build-dir/downloads/libufdt` | libufdt build fix |

## kernel-source/

Applied to the **fresh per-build temp copy** of the kernel source. That
copy is recreated every build, so a plain `patch -p1` always applies to a
clean tree — a failure is a real error (the build aborts).

| Patch | Patches | Why |
|---|---|---|
| `ohos-adaptation.patch` | `drivers/`, `include/`, `kernel/fork.c`, … | OHOS kernel drivers: hilog, accesstokenid, blackbox, hievent, binder token-id, … — the X23 patch with its `drivers/Kconfig` and `drivers/Makefile` hunks regenerated for this tree |
| `ohos-binder-secctx.patch` | `drivers/android/binder.c` | restores `node->txn_security_ctx` (Volla's tree hard-codes 0): without the caller's SELinux context samgr denies every SA call and init restarts the system after ~55 s |
| `hdf.patch` (+ `hdf_patch.sh`) | HDF driver framework | applied via the helper script — it also symlinks/copies the in-tree HDF repos |
| `hmdfs.patch`, `sharefs.patch` | `fs/` | the OHOS hmdfs and sharefs filesystems (same as the X23) |
| `hyperhold.patch` (+ `hyperhold_patch.sh`) | `mm/`, `drivers/block/zram/` | HYPERHOLD, applied via the helper script (same as the X23) |

To add a kernel-source patch, drop a `*.patch` here — `build_kernel.sh`
globs the directory (skipping `hdf.patch` and `hyperhold.patch`, which the helper scripts own).
Patches apply in glob (alphabetical) order; prefix with `NN-` if a
specific order is required.
