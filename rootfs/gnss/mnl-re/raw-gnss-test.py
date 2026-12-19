#!/usr/bin/env python3
"""raw-gnss-test.py -- round 85: is the kernel path really delivering the
firmware's answers to a plain reader?

The library still reports MNL_INIT_FAIL even though the driver log shows the
firmware answering every boot frame, and injecting that same answer into a pty
*does* change the library's behaviour.  So this sends the very same 116-byte
MNL boot frame through /dev/gnss0 from userspace and prints whatever the
firmware sends back, with no library in the way.
"""
import os
import select
import sys
import time

BOOT = bytes.fromhex(
    "aaf06e0008fe1a00"
    "00000000c301a502"
    "0000000000780080"
    "04807b002d000000"
    "000005009d00003c"
    "000000000000dc00"
    "c100000000000000"
    "0000000000000000"
    "050000002800ff00"
    "8000470064005000"
    "d8005000bb000300"
    "3c006f0089008800"
    "0200fb0001000000"
    "48494a4b4c4d4e4f"
    "3b11aa0f")

print("frame len =", len(BOOT), "head =", BOOT[:6].hex(), "tail =", BOOT[-2:].hex())
assert BOOT[:2] == b"\xaa\xf0" and BOOT[-2:] == b"\xaa\x0f"
assert (BOOT[2] | (BOOT[3] << 8)) == len(BOOT) - 6, "payload length mismatch"

fd = os.open("/dev/gnss0", os.O_RDWR)
print("opened /dev/gnss0 fd =", fd)
time.sleep(0.5)

n = os.write(fd, BOOT)
print("wrote", n, "bytes")

t0 = time.time()
got = 0
while time.time() - t0 < 12:
    r, _, _ = select.select([fd], [], [], 1.0)
    if not r:
        print("[%5.2f] (no data)" % (time.time() - t0))
        continue
    data = os.read(fd, 512)
    got += len(data)
    print("[%5.2f] RX %d: %s" % (time.time() - t0, len(data), data.hex()))

print("total RX bytes =", got)
os.close(fd)
print("STATE=raw-gnss-test-done rx_bytes=%d" % got)
sys.exit(0 if got else 3)
