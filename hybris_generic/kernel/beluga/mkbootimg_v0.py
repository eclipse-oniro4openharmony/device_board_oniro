#!/usr/bin/env python3
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
"""Android boot image, header version 0 (all the MSM8909W bootloader reads)."""
import argparse, hashlib, struct
p = argparse.ArgumentParser()
for a in ('kernel', 'ramdisk', 'cmdline', 'output'):
    p.add_argument('--' + a, required=True)
p.add_argument('--pagesize', type=int, default=2048)
p.add_argument('--base', type=lambda x: int(x, 0), default=0)
p.add_argument('--kernel_offset', type=lambda x: int(x, 0), default=0x8000)
p.add_argument('--ramdisk_offset', type=lambda x: int(x, 0), default=0x02000000)
p.add_argument('--tags_offset', type=lambda x: int(x, 0), default=0x01e00000)
a = p.parse_args()
k, r = open(a.kernel, 'rb').read(), open(a.ramdisk, 'rb').read()
c = a.cmdline.encode()
assert len(c) < 512, 'cmdline too long'
assert a.base + a.kernel_offset + len(k) < a.base + a.tags_offset, 'kernel overlaps the tags'
h = hashlib.sha1()
for b in (k, r, b''):
    h.update(b); h.update(struct.pack('<I', len(b)))
hdr = b'ANDROID!' + struct.pack('<10I', len(k), a.base + a.kernel_offset, len(r),
    a.base + a.ramdisk_offset, 0, a.base + 0xf00000, a.base + a.tags_offset, a.pagesize, 0, 0)
hdr += struct.pack('<16s512s32s1024s', b'', c, h.digest(), b'')
pad = lambda b: b + b'\0' * (-len(b) % a.pagesize)
open(a.output, 'wb').write(pad(hdr) + pad(k) + pad(r))
