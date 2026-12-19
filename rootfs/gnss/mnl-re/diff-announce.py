#!/usr/bin/env python3
"""diff-announce.py -- byte-exact comparison of boot announces.

Usage: diff-announce.py ours.hex android.hex
Prints the payload length, the differing byte positions and both values, and
then a halfword view of the payload[24..64] window so the field alignment can be
read off directly.
"""
import sys


def load(p):
    h = open(p).read()
    h = "".join(c for c in h if c in "0123456789abcdefABCDEF")
    return bytes.fromhex(h)


def payload(b):
    # AA F0 | len_lo len_hi | payload | AA 0F   (len covers the payload)
    n = b[2] | (b[3] << 8)
    return b[4:4 + n], n


def main():
    a, b = load(sys.argv[1]), load(sys.argv[2])
    pa, na = payload(a)
    pb, nb = payload(b)
    print("ours   : frame %d B, payload %d B" % (len(a), na))
    print("android: frame %d B, payload %d B" % (len(b), nb))
    n = min(len(pa), len(pb))
    diffs = [i for i in range(n) if pa[i] != pb[i]]
    print("differing payload bytes: %d" % len(diffs))
    for i in diffs:
        print("   [%3d] ours %02x   android %02x" % (i, pa[i], pb[i]))
    print("\nhalfword view (LE u16) of payload[24..64]:")
    print("  idx  ours   android   same?")
    for i in range(24, min(64, n - 1), 2):
        ua = pa[i] | (pa[i + 1] << 8)
        ub = pb[i] | (pb[i + 1] << 8)
        print("  %3d  0x%04x 0x%04x  %s"
              % (i, ua, ub, "same" if ua == ub else "DIFF"))
    print("\nhexdump ours   [24..64]: %s" % pa[24:64].hex())
    print("hexdump android[24..64]: %s" % pb[24:64].hex())


main()
