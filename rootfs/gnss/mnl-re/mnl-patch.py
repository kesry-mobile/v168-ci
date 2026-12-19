#!/usr/bin/env python3
"""mnl-patch.py -- make an experiment copy of MTK's libmnl.so with one branch
flipped, so we can watch what the library does *after* stage 1 of the DSP boot
handshake (the stage that never completes on this phone).

The boot state machine lives in the function at 0x521c (Thumb).  Its stage-1
accept test is

    627c:  ldr  r3, [sp, #84]
    627e:  cmp  r6, r3
    6280:  beq.n 630c        ; <-- only taken when the DSP's status matches

0x630c is the "stage 1 done" continuation.  Flipping `beq.n` (0xD044) to the
unconditional `b.n` (0xE044) makes the library believe stage 1 succeeded, so we
can observe (and answer) whatever it sends next.

usage: mnl-patch.py <in.so> <out.so> [--stage1-force] [--nop-retry]
"""
import os
import shutil
import sys

PATCHES = {
    'stage1-force': (0x6281, 0xd0, 0xe0,
                     'beq.n 630c -> b.n 630c (pretend stage 1 succeeded)'),
    # 62a4: cmp r4, #4 ; bhi 6324  ->  never give up: 0xD83D -> 0xD83D with
    'disp-force': (0x187a9, 0xd1, 0xe0,
                   'frame dispatcher: never take the "state 2/3, drop it" path'),
    'disp-force2': (0x187c3, 0xd1, 0xe0,
                    'frame dispatcher: never take the "state 3, drop it" path'),
    'nop-retry': (0x62a5, 0x2c, 0x20,
                  'cmp r4,#4 -> cmp r4,#0 handled via byte 0x2c->0x20'),
    # deliberately broken: proves whether a patched copy is the one that loads
    'loadtest': (0x92ea, 0x10, 0x00,
                 'write() wrapper -> udf (the harness must die if this loads)'),
    # multi-byte patch: the boot narration at 0x62e4/0x631a/0x6352... is gated on
    # this getter returning 1 (b/150f4 returns the library's debug type).  Force
    # it so the narration ("retry = %d, dsp/host = %d/%d, timeout = %d",
    # "BootCode hang up in stage1", "DSPIN exited...") actually prints.
    'dbgtype1': (0x150f4, bytes.fromhex('01487844'), bytes.fromhex('01207047'),
                 'debug-type getter -> return 1 (unlock the boot narration)'),
    # The boot loop polls bit 0x8000 of its status word and only leaves the
    # "waiting for the DSP" state when the RX path clears it - which the
    # firmware's answer never does.  NOP-ing that branch makes the loop treat
    # "bit clear" as true, i.e. pretends a reply was accepted, so we can see
    # what the library does next (the state compare at 0x627c still runs).
    'waitbit-clear': (0x6256, bytes.fromhex('09d1'), bytes.fromhex('00bf'),
                      'bit 0x8000 still set -> nop (pretend the reply was accepted)'),
}


def main():
    src, dst = sys.argv[1], sys.argv[2]
    wanted = [a for a in sys.argv[3:] if a.startswith('--')] or ['--stage1-force']
    data = bytearray(open(src, 'rb').read())
    for w in wanted:
        name = w[2:]
        off, old, new, why = PATCHES[name]
        if isinstance(old, int):
            old, new = bytes([old]), bytes([new])
        cur = bytes(data[off:off + len(old)])
        assert cur == old, 'bytes at 0x%x are %s, expected %s' % (
            off, cur.hex(), old.hex())
        data[off:off + len(new)] = new
        print('patched %-14s 0x%x: %s -> %s  (%s)' % (
            name, off, old.hex(), new.hex(), why))
    open(dst, 'wb').write(bytes(data))
    print('wrote %s (%d bytes)' % (dst, len(data)))


if __name__ == '__main__':
    main()
