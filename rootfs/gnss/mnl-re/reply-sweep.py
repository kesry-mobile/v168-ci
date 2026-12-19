#!/usr/bin/env python3
"""Sweep reply shapes at the library's own boot handshake.

Runs mnld-lite in the socketpair "fake firmware" mode and answers the announce
frame (116 bytes) with a few different, *checksum-correct* frames, to see whether
any of them makes the library's boot state machine move on (different frames
sent, or the retry/give-up pattern changing at all).

A reply changed nothing for the real firmware bytes, which is suspicious: it
suggests the RX path never accepts a frame in this process.  If a different
shape does change the pattern, the answer is in the reply content; if none does,
the blocker is the RX path itself (or the kernel link).
"""
import os
import re
import struct
import subprocess
import sys

MNL = "/root/mnld-lite/mnld-lite-fake"
ENV = dict(os.environ)
ENV["MNL_WORKDIR"] = "/root/gpswd"
ENV["LD_LIBRARY_PATH"] = "/root/armhf:/root/mnld-lite"
ENV["LD_PRELOAD"] = "/root/libbionicthr.so:/root/libbionicshim.so"


def frame(type_, cmd, data):
    payload = bytes([type_, 0xFE, cmd & 0xFF, (cmd >> 8) & 0xFF]) + data
    ck = (sum(payload) + len(payload) + 2) & 0xFFFF
    payload += struct.pack("<H", ck)
    return b"\xaa\xf0" + struct.pack("<H", len(payload)) + payload + b"\xaa\x0f"


CANDIDATES = [
    ("none (control)", None),
    ("real fw: type 31 cmd 0", bytes.fromhex("aaf00e0031fe000043130000000000009301aa0f")),
    ("type 08 cmd 0 (echo of announce type)", frame(0x08, 0x0000, bytes(8))),
    ("type 05 cmd 0 (echo of command type)", frame(0x05, 0x0000, bytes(8))),
    ("type 31 cmd 1a (reply to announce cmd)", frame(0x31, 0x001A, bytes(8))),
    ("type 31 cmd 0 data=0 (state 0)", frame(0x31, 0x0000, bytes(8))),
    ("type 08 cmd 1a data=announce tail", frame(0x08, 0x001A,
                                                bytes.fromhex("c301a5020000000000780080"))),
]

for label, rep in CANDIDATES:
    env = dict(ENV)
    if rep is not None:
        env["MNL_FAKE_REPLY"] = rep.hex()
        env["MNL_FAKE_LEN"] = "116"
        env["MNL_FAKE_DELAYMS"] = "15"
    cmd = ["timeout", "40", "qemu-armhf", "-L", "/root/armhf"]
    for k in ("LD_LIBRARY_PATH", "LD_PRELOAD"):
        cmd += ["-E", "%s=%s" % (k, env[k])]
    cmd += [MNL, "fake", "8", "0xfe"]
    out = subprocess.run(cmd, env=env, capture_output=True, text=True, cwd="/root/mnld-lite").stdout
    pat = {}
    for m in re.finditer(r"FAKEFW: RX (\d+)", out):
        pat[int(m.group(1))] = pat.get(int(m.group(1)), 0) + 1
    events = [l for l in out.splitlines() if "EVENT" in l or "RESULT" in l]
    print("== %-38s frames=%s" % (label, sorted(pat.items())))
    for e in events:
        print("     %s" % e.strip())
