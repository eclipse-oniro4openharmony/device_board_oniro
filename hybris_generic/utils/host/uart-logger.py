#!/usr/bin/env python3
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
#
# Capture a phone's serial console into a size-capped log, for the USB host
# that holds the UART adapter (the Raspberry Pi of the test rig).
#
# usage: uart-logger.py [--dev PATH] [--baud N] [--out FILE] [--max-mb N]
#
# Each line is prefixed with the host's wall-clock time, so boot timings can
# be read from the log. When FILE reaches --max-mb it is rotated to FILE.1
# (one generation kept). The adapter may come and go: the logger waits for
# the device node and reopens it.
import argparse
import datetime
import os
import sys
import termios
import time

BAUDS = {9600: termios.B9600, 57600: termios.B57600, 115200: termios.B115200,
         230400: termios.B230400, 921600: termios.B921600}


def open_raw(dev, baud):
    fd = os.open(dev, os.O_RDONLY | os.O_NOCTTY)
    attrs = termios.tcgetattr(fd)
    # iflag, oflag, cflag, lflag, ispeed, ospeed, cc
    attrs[0] = 0
    attrs[1] = 0
    attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
    attrs[3] = 0
    attrs[4] = attrs[5] = BAUDS[baud]
    attrs[6][termios.VMIN] = 1
    attrs[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    return fd


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--dev', default='/dev/serial/by-id/usb-FTDI_FT232R_USB_UART_BG04PUX3-if00-port0')
    ap.add_argument('--baud', type=int, default=115200, choices=sorted(BAUDS))
    ap.add_argument('--out', default='/tmp/uart/console.log')
    ap.add_argument('--max-mb', type=int, default=64)
    a = ap.parse_args()
    os.makedirs(os.path.dirname(a.out), exist_ok=True)
    limit = a.max_mb << 20

    log = open(a.out, 'ab', buffering=0)
    at_bol = True

    def write(data):
        nonlocal log, at_bol
        out = bytearray()
        for line in data.splitlines(keepends=True):
            if at_bol:
                out += datetime.datetime.now().strftime('[%H:%M:%S.%f')[:-3].encode() + b'] '
            out += line.replace(b'\r', b'')
            at_bol = line.endswith(b'\n')
        log.write(out)
        if log.tell() >= limit:
            log.close()
            os.replace(a.out, a.out + '.1')
            log = open(a.out, 'ab', buffering=0)

    while True:
        if not os.path.exists(a.dev):
            time.sleep(1)
            continue
        try:
            fd = open_raw(a.dev, a.baud)
        except OSError as e:
            print(f'open {a.dev}: {e}', file=sys.stderr)
            time.sleep(2)
            continue
        write(f'\n=== uart-logger: opened {a.dev} at {a.baud} ===\n'.encode())
        try:
            while True:
                data = os.read(fd, 4096)
                if not data:
                    break
                write(data)
        except OSError as e:
            write(f'\n=== uart-logger: {e} ===\n'.encode())
        finally:
            os.close(fd)
        time.sleep(1)


if __name__ == '__main__':
    main()
