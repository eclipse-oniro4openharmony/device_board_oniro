/*
 * Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
 * SPDX-License-Identifier: Apache-2.0
 *
 * Static, libc-free "reboot <arg>" for aarch64: sync, then
 * reboot(LINUX_REBOOT_CMD_RESTART2, arg). The default arg is "bootloader".
 *
 * The Halium initramfs has only busybox reboot, which takes no reboot
 * argument. init-chainload.sh's bring-up timer uses this to send a hung
 * boot back to fastboot.
 *
 * Build: clang --target=aarch64-linux-gnu -static -nostdlib -O2 -o rebootbl rebootbl.c
 * (kernel/bluejay/build_boot_img_chainload.sh does it with the kernel clang).
 * From the Ubuntu Touch port (frankplus/google-bluejay, test/tools).
 */
static long sc(long n, long a, long b, long c, long d)
{
    register long x8 __asm__("x8") = n;
    register long x0 __asm__("x0") = a;
    register long x1 __asm__("x1") = b;
    register long x2 __asm__("x2") = c;
    register long x3 __asm__("x3") = d;
    __asm__ volatile("svc 0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3) : "memory");
    return x0;
}

__attribute__((noreturn)) void _start_c(long *sp)
{
    long argc = sp[0];
    const char *arg = argc > 1 ? (const char *)sp[2] : "bootloader";
    sc(81, 0, 0, 0, 0);                                       /* sync */
    sc(142, 0xfee1dead, 0x28121969, 0xA1B2C3D4, (long)arg);  /* reboot RESTART2 */
    for (;;) {
        sc(93, 1, 0, 0, 0);                                   /* exit(1) */
    }
}

__asm__(".global _start\n_start:\n mov x0, sp\n b _start_c\n");
