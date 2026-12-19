#!/usr/bin/env python3
"""dsp-fifo.py -- talk to MTK's MNL library through a FIFO instead of a pty.

Why a FIFO: the library picks its UART boot path when its DSP descriptor is a
tty (pty), and /dev/null hides every byte.  A FIFO is *not* a tty -- termios
ioctls fail with ENOTTY exactly like they do on the phone's /dev/stpgps
character device -- while the simulator can still inject arbitrary
DSP->host bytes.  So a FIFO run behaves like the phone and still lets us
answer (or not answer) each host frame.

usage:
  dsp-fifo.py [--to-boot HEX] [--to-poll HEX] [--beacon HEX]
              [--beacon-ms N] [--runtime N] [--boot-replies N]

  --to-boot  bytes returned for every boot announce (payload starts 08 fe)
  --to-poll  bytes returned for every COMD4/poll    (payload starts 05 fe)
  --beacon   bytes pushed to the host every --beacon-ms, unprompted
Defaults reproduce the real firmware on the phone: it answers the boot announce
with the same 20-byte frame over and over and never answers a poll.
"""
import argparse
import os
import select
import signal
import subprocess
import sys
import time

HDR = b"\xaa\xf0"
TAIL = b"\xaa\x0f"

# Captured on the phone (i1662), the CONNSYS GNSS answer, byte for byte:
BOOT_REPLY = "aaf00e0031fe000043130000000000009301aa0f"


def hexs(b):
    return " ".join("%02x" % c for c in b)


def split_frames(buf):
    """Yield (frame, rest) for every complete AA F0 .. AA 0F frame in buf."""
    frames = []
    while True:
        i = buf.find(HDR)
        if i < 0:
            return frames, buf[-0:] if len(buf) < 4 else buf
        if len(buf) < i + 4:
            return frames, buf[i:]
        plen = buf[i + 2] | (buf[i + 3] << 8)
        total = 4 + plen + 2
        if len(buf) < i + total:
            return frames, buf[i:]
        frame = buf[i:i + total]
        if frame[-2:] != TAIL:
            frames.append(("bad", frame))
            buf = buf[i + 2:]
            continue
        frames.append(("ok", frame))
        buf = buf[i + total:]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--to-boot", default=BOOT_REPLY)
    ap.add_argument("--to-poll", default="")
    ap.add_argument("--to-any", default="",
                    help="bytes returned for any other host frame "
                         "(e.g. stage-2 code fragments)")
    ap.add_argument("--beacon", default="")
    ap.add_argument("--beacon-ms", type=int, default=0)
    ap.add_argument("--runtime", default="25")
    ap.add_argument("--delay-ms", type=int, default=0,
                    help="delay every reply by N ms (does the library need the "
                         "answer to arrive *after* it armed its wait flag?)")
    ap.add_argument("--no-reply-after", type=int, default=0,
                    help="stop replying to boot after N replies")
    ap.add_argument("--harness", default="/root/mnld-lite/mnld-lite")
    ap.add_argument("--workdir", default="/tmp/gpstest")
    args = ap.parse_args()

    def h2b(s):
        return bytes.fromhex(s.replace(" ", "").replace(":", ""))

    to_boot = h2b(args.to_boot)
    to_poll = h2b(args.to_poll)
    beacon = h2b(args.beacon)
    to_any = h2b(args.to_any)

    os.makedirs(args.workdir, exist_ok=True)
    fifo = os.path.join(args.workdir, "dsp.fifo")
    if os.path.exists(fifo):
        os.unlink(fifo)
    os.mkfifo(fifo, 0o666)

    env = dict(os.environ)
    env["LD_LIBRARY_PATH"] = os.environ.get("SIM_LDLP") or "/root/armhf:/root/mnld-lite"
    env["LD_PRELOAD"] = os.environ.get("SIM_PRELOAD") or "/root/libbionicshim.so"
    env["MNL_WORKDIR"] = args.workdir
    env["MNL_DBGLEVEL"] = env.get("MNL_DBGLEVEL", "3")

    cmd = [args.harness, fifo, args.runtime, "0xfe"]
    print("dsp-fifo: fifo=%s cmd=%s" % (fifo, " ".join(cmd)), flush=True)
    # Open the FIFO *before* starting the harness: an O_RDWR open of a FIFO
    # never blocks, and doing it first means not a single byte written during
    # the library's early boot can be missed (a 2.5 s sleep used to lose the
    # whole first attempt).
    fd = os.open(fifo, os.O_RDWR | os.O_NONBLOCK)
    proc = subprocess.Popen(cmd, env=env, stdout=sys.stdout,
                            stderr=subprocess.STDOUT)

    t0 = time.time()
    buf = b""
    nboot = npoll = 0
    replies = 0
    recent = []          # (time, bytes) of our own replies: a FIFO echoes them
    next_beacon = (time.time() + args.beacon_ms / 1000.0
                   if beacon and args.beacon_ms else None)
    try:
        while proc.poll() is None:
            timeout = 0.2
            if next_beacon:
                timeout = max(0.0, min(timeout, next_beacon - time.time()))
            r, _, _ = select.select([fd], [], [], timeout)
            if next_beacon and time.time() >= next_beacon:
                os.write(fd, beacon)
                print("[%7.3f] SIM->DSP(beacon) %d: %s" %
                      (time.time() - t0, len(beacon), hexs(beacon)), flush=True)
                next_beacon = time.time() + args.beacon_ms / 1000.0
            if not r:
                continue
            try:
                data = os.read(fd, 8192)
            except OSError:
                continue
            if not data:
                continue
            buf += data
            frames, buf = split_frames(buf)
            for kind, frame in frames:
                if any(frame == rr for _, rr in recent):
                    continue        # our own reply coming back round the FIFO
                pay = frame[4:-2]
                tag = "boot" if pay[:2] == b"\x08\xfe" else (
                    "poll" if pay[:2] == b"\x05\xfe" else "?")
                print("[%7.3f] DSP<-HOST %-4s %3d: %s" %
                      (time.time() - t0, tag, len(frame), hexs(frame[:24])), flush=True)
                reply = b""
                if tag == "boot":
                    nboot += 1
                    if not (args.no_reply_after and nboot > args.no_reply_after):
                        reply = to_boot
                elif tag == "poll":
                    npoll += 1
                    reply = to_poll
                else:
                    reply = to_any
                if reply:
                    if args.delay_ms:
                        time.sleep(args.delay_ms / 1000.0)
                    os.write(fd, reply)
                    replies += 1
                    recent.append((time.time(), reply))
                    recent[:] = [(t, b) for t, b in recent
                                 if time.time() - t < 3.0]
                    print("[%7.3f] DSP->HOST(%s) %d: %s" %
                          (time.time() - t0, tag, len(reply), hexs(reply)), flush=True)
    except KeyboardInterrupt:
        pass
    finally:
        if proc.poll() is None:
            proc.send_signal(signal.SIGKILL)
        print("dsp-fifo: done boots=%d polls=%d replies=%d" % (nboot, npoll, replies),
              flush=True)


if __name__ == "__main__":
    main()
