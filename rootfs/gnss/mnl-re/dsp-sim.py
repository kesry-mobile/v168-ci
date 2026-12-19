#!/usr/bin/env python3
"""dsp-sim.py -- answer MTK's MNL boot handshake by hand.

Round 85: on the phone the CONNSYS GNSS firmware *does* answer (the frames were
captured on the kernel side), but the library still reports MNL_INIT_FAIL.  To
separate "the library never sees the answer" from "the library does not accept
this answer", run the same library against a pty and inject the exact bytes the
real firmware sent.

  dsp-sim.py [--reply-hex HEX] [--delay-ms N] [--boot-only] -- <harness args>

The harness (mnld-lite) is started with this pty's slave path as the DSP port.
Every byte it writes is split into MNL frames (AA F0 len_lo len_hi ... AA 0F),
printed, and answered with --reply-hex.
"""
import argparse
import os
import select
import signal
import subprocess
import sys
import time

# Captured from the real firmware (i1658, CONNSYS on mainline Linux):
#   20 bytes: aa f0 | 0e 00 | 31 fe 00 00 43 13 00 00 00 00 00 00 93 01 | aa 0f
REPLY_DEFAULT = "aaf00e0031fe000043130000000000009301aa0f"

MNL_HDR = b"\xaa\xf0"
MNL_TAIL = b"\xaa\x0f"


def split_frames(buf):
    """Yield (frame, rest) for every complete AA F0 ... AA 0F frame in buf."""
    frames = []
    while True:
        i = buf.find(MNL_HDR)
        if i < 0:
            return frames, buf
        if len(buf) < i + 4:
            return frames, buf[i:]
        plen = buf[i + 2] | (buf[i + 3] << 8)
        total = 4 + plen + 2
        if len(buf) < i + total:
            return frames, buf[i:]
        frame = buf[i:i + total]
        if frame[-2:] != MNL_TAIL:
            # resync one byte further
            frames.append(("bad", frame))
            buf = buf[i + 2:]
            continue
        frames.append(("ok", frame))
        buf = buf[i + total:]


def hexs(b):
    return " ".join("%02x" % c for c in b)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--reply-hex", default=REPLY_DEFAULT,
                    help="bytes to answer every host frame with (hex)")
    ap.add_argument("--delay-ms", type=int, default=0)
    ap.add_argument("--boot-only", action="store_true",
                    help="only answer frames whose payload starts with 08 fe")
    ap.add_argument("--max-replies", type=int, default=100)
    ap.add_argument("--runtime", default="30")
    ap.add_argument("--clock", default="0xff")
    ap.add_argument("harness", nargs="?", default="/root/mnld-lite/mnld-lite")
    args = ap.parse_args()

    reply = bytes.fromhex(args.reply_hex.replace(" ", ""))

    master, slave = os.openpty()
    slave_name = os.ttyname(slave)
    os.set_blocking(master, False)
    print("dsp-sim: pty %s, reply %s (%d bytes)" %
          (slave_name, hexs(reply), len(reply)), flush=True)

    env = dict(os.environ)
    env["LD_LIBRARY_PATH"] = "/root/armhf:/root/mnld-lite"
    env["LD_PRELOAD"] = "/root/libbionicshim.so"
    env["MNL_WORKDIR"] = "/var/lib/v168-gps-sim"

    cmd = [args.harness, slave_name, args.runtime, args.clock]
    print("dsp-sim: exec %s" % " ".join(cmd), flush=True)
    t0 = time.time()
    proc = subprocess.Popen(cmd, env=env, stdout=sys.stdout,
                            stderr=subprocess.STDOUT, close_fds=True)

    buf = b""
    replies = 0
    try:
        while proc.poll() is None:
            r, _, _ = select.select([master], [], [], 0.5)
            if not r:
                continue
            try:
                data = os.read(master, 4096)
            except OSError:
                continue
            if not data:
                continue
            buf += data
            frames, buf = split_frames(buf)
            for kind, frame in frames:
                t = time.time() - t0
                print("[%7.3f] HOST->DSP %s %d: %s" %
                      (t, kind, len(frame), hexs(frame)), flush=True)
                want = True
                if args.boot_only:
                    want = (len(frame) > 6 and frame[4:6] == b"\x08\xfe")
                if not want or replies >= args.max_replies:
                    continue
                replies += 1
                if args.delay_ms:
                    time.sleep(args.delay_ms / 1000.0)
                os.write(master, reply)
                print("[%7.3f] DSP->HOST %d: %s" %
                      (time.time() - t0, len(reply), hexs(reply)), flush=True)
    except KeyboardInterrupt:
        pass
    finally:
        if proc.poll() is None:
            proc.send_signal(signal.SIGKILL)
        print("dsp-sim: done, replies=%d" % replies, flush=True)


if __name__ == "__main__":
    main()
