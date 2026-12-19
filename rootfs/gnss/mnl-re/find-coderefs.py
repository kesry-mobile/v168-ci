#!/usr/bin/env python3
"""find-coderefs.py -- locate the code that references chosen .rodata strings.

MTK's ARM code loads a .rodata address with the classic PIC pair

    ldr  rN, [pc, #imm]     ; rN = pool word  (= target - (A + 4))
    add  rN, pc             ; rN = target

so for a known string address T we can search every `ldr rN,[pc,#imm]` whose
pool word V, paired with a nearby `add rN, pc` at address A, satisfies
V + A + 4 == T.  That points straight at the code that prints/uses the string.

usage: find-coderefs.py <elf> <hexaddr> [hexaddr ...]
"""
import re
import subprocess
import sys


def main():
    so = sys.argv[1]
    targets = set(int(a, 16) for a in sys.argv[2:])
    out = subprocess.run(['arm-linux-gnueabihf-objdump', '-d', '--no-show-raw-insn', so],
                         capture_output=True, text=True).stdout
    lines = [l.replace('\\t', ' ').replace('\t', ' ') for l in out.splitlines()]
    ldr_re = re.compile(r'^\s*([0-9a-f]+):\s+ldr(?:\.w)?\s+r(\d+), \[pc, #(\d+)\]')
    add_re = re.compile(r'^\s*([0-9a-f]+):\s+add(?:\.w)?\s+r(\d+), pc\b')
    ldrs, adds = [], []
    for l in lines:
        m = ldr_re.match(l)
        if m:
            ldrs.append((int(m.group(1), 16), int(m.group(2)), int(m.group(3))))
            continue
        m = add_re.match(l)
        if m:
            adds.append((int(m.group(1), 16), int(m.group(2))))
    print("parsed %d pc-relative ldr, %d add rN,pc" % (len(ldrs), len(adds)))
    d = open(so, 'rb').read()

    def word(v):
        return int.from_bytes(d[v:v + 4], 'little')

    adds_by_reg = {}
    for a, n in adds:
        adds_by_reg.setdefault(n, []).append(a)

    found = {}
    for (L, N, imm) in ldrs:
        P = L + 4 + imm
        if P + 4 > len(d):
            continue
        V = word(P)
        if V > 0x200000:
            continue
        for A in adds_by_reg.get(N, []):
            if A < L or A > L + 64:
                continue
            T = V + A + 4
            if T in targets:
                found.setdefault(T, set()).add(A)
    for t in sorted(found):
        print("str @0x%x  used by code: %s" % (t, " ".join('0x%x' % a for a in sorted(found[t]))))


if __name__ == '__main__':
    main()
