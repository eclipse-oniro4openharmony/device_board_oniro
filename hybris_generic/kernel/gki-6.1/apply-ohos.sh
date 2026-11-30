#!/bin/bash
#
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
# Licensed under the Apache License, Version 2.0 (the "License").
#
# Apply the OHOS kernel changes to a UBports android14-6.1-halium (GKI
# 6.1.145) tree. Shared by the GKI 6.1 phones: the Volla Plinius
# (kernel/ansuz) and the Pixel 6a (kernel/bluejay).
#
# usage: apply-ohos.sh KERNEL_SRC
#
# The tree must be pristine apart from the device port's own patches (the
# callers reset it first). Copies config/openharmony.config to
# arch/arm64/configs/; the caller adds it to the defconfig list.
#
# Order: ohos-adaptation owns drivers/ + include/; hmdfs owns fs/hmdfs/ and
# two anchor hunks in fs/Kconfig + fs/Makefile. The two never touch the same
# file. The staged patches (2026-08-02) were diffed against a tree with the
# first two applied, so they come after them: ohos-fs-staged owns
# fs/{sharefs,epfs,dec} + anchors + one selinux SE_SBGENFS line;
# ohos-dfx-staged owns drivers/staging/{hisysevent,zerohung,hungtask,
# blackbox,ucollection} + anchors + include/dfx + blackbox headers + the
# kernel/hung_task.c handoff hunks. ohos-usb-f-generic owns
# drivers/usb/gadget/function/{f_generic.c,u_generic.h} (OHOS linux-6.6,
# ported to 6.1) + anchors in the gadget Kconfig and function Makefile: the
# FunctionFS variant the HDF USB function DDK drives for MTP/PTP.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KERNEL_SRC="${1:?usage: apply-ohos.sh KERNEL_SRC}"

for p in ohos-adaptation hmdfs ohos-fs-staged ohos-dfx-staged ohos-usb-f-generic; do
    echo "Applying $p.patch..."
    git -C "$KERNEL_SRC" apply --whitespace=nowarn "$HERE/patches/kernel-source/$p.patch"
done
cp "$HERE/config/openharmony.config" "$KERNEL_SRC/arch/arm64/configs/openharmony.config"
