#!/usr/bin/env python3
"""dsp-probe.py -- round 85: drive the CONNSYS GNSS firmware by hand.

The library writes its MNL boot frame, sends three 12-byte polls, reads the
firmware's answer -- and then retries and fails, i.e. it rejects that answer.
This probe sends whatever frames we ask for out of /dev/gnss0 and prints every
answer, so the protocol can be mapped without the library in the way.

  dsp-probe.py [--gap-ms N] [--listen-s N] FRAME_HEX [FRAME_HEX ...]

Named shortcuts: boot, poll, final (the three frames the library sends).
"""
import argparse
import os
import select
import sys
import time

FRAMES = {
    # the library's 116-byte MNL boot frame
    "boot": ("aaf06e0008fe1a00" "00000000c301a502" "0000000000780080"
             "04807b002d000000" "000005009d00003c" "000000000000dc00"
             "c100000000000000" "0000000000000000" "050000002800ff00"
             "8000470064005000" "d8005000bb000300" "3c006f0089008800"
             "0200fb0001000000" "48494a4b4c4d4e4f" "3b11aa0f"),
    # the 12-byte poll it repeats
    "poll": "aaf00600" "05fe04000d01" "aa0f",
    # the 15-byte frame it sends when it gives up
    "final": "aaf00900" "05fe3200000100 3f01".replace(" ", "") + "aa0f",
}


def frame_bytes(spec):
    if spec in FRAMES:
        return bytes.fromhex(FRAMES[spec])
    return bytes.fromhex(spec.replace(" ", ""))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("frames", nargs="+", help="frame names or hex")
    ap.add_argument("--gap-ms", type=int, default=20,
                    help="delay between frames")
    ap.add_argument("--listen-s", type=float, default=5.0,
                    help="how long to listen after the last frame")
    ap.add_argument("--repeat", type=int, default=1,
                    help="repeat the whole sequence N times")
    ap.add_argument("--repeat-gap-ms", type=int, default=0)
    ap.add_argument("--dev", default="/dev/gnss0")
    args = ap.parse_args()

    fd = os.open(args.dev, os.O_RDWR)
    print("opened %s fd=%d" % (args.dev, fd), flush=True)
    time.sleep(0.3)

    t0 = time.time()

    def drain(seconds):
        total = 0
        end = time.time() + seconds
        while time.time() < end:
            r, _, _ = select.select([fd], [], [], 0.2)
            if not r:
                continue
            data = os.read(fd, 512)
            total += len(data)
            print("[%6.2f] RX %d: %s" % (time.time() - t0, len(data),
                                         data.hex()), flush=True)
        return total

    for rep in range(args.repeat):
        for spec in args.frames:
            buf = frame_bytes(spec)
            n = os.write(fd, buf)
            print("[%6.2f] TX %s %d: %s" % (time.time() - t0, spec, n,
                                            buf.hex()), flush=True)
            drain(0.05)
            time.sleep(args.gap_ms / 1000.0)
        if args.repeat_gap_ms:
            time.sleep(args.repeat_gap_ms / 1000.0)

    total = drain(args.listen_s)
    print("total RX bytes = %d" % total, flush=True)
    os.close(fd)
    print("STATE=dsp-probe-done rx_bytes=%d" % total)
    return 0


if __name__ == "__main__":
    sys.exit(main())
