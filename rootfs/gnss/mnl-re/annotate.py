#!/usr/bin/env python3
"""annotate.py -- annotate a range of libmnl.so's disassembly with the .rodata
string each `ldr rN,[pc,#imm]` + `add rN, pc` pair resolves to.

The PIC idiom is

    ldr  rN, [pc, #imm]     ; pool word W at L+4+imm
    add  rN, pc             ; pc = A+4, so target = W + A + 4

Printing target strings next to the instructions turns the stripped boot state
machine into something readable.

usage: annotate.py <elf> <start> <stop>
"""
import re
import subprocess
import sys

def _hexarg(i):
    try:
        return int(sys.argv[i], 16)
    except (IndexError, ValueError):
        return 0


SO = sys.argv[1]
START = _hexarg(2)
STOP = _hexarg(3)


def main():
    d = open(SO, 'rb').read()
    out = subprocess.run(['arm-linux-gnueabihf-objdump', '-d', '-M', 'force-thumb',
                          '--no-show-raw-insn',
                          '--start-address=0x%x' % START, '--stop-address=0x%x' % STOP,
                          SO], capture_output=True, text=True).stdout
    lines = out.splitlines()
    ldr_re = re.compile(r'^\s*([0-9a-f]+):\s+ldr(?:\.w)?\s+r(\d+), \[pc, #(\d+)\]')
    add_re = re.compile(r'^\s*([0-9a-f]+):\s+add(?:\.w)?\s+r(\d+), pc\b')
    # collect
    parsed = []
    for l in lines:
        m = ldr_re.match(l)
        if m:
            parsed.append(('ldr', int(m.group(1), 16), int(m.group(2)), int(m.group(3))))
            continue
        m = add_re.match(l)
        if m:
            parsed.append(('add', int(m.group(1), 16), int(m.group(2)), 0))
            continue
        parsed.append(('other', 0, 0, 0))

    # resolve: for each add, look back for a matching ldr of the same reg
    resolved = {}
    for i, (kind, a, n, imm) in enumerate(parsed):
        if kind != 'add':
            continue
        for j in range(i - 1, max(-1, i - 6), -1):
            k2, L, N2, imm2 = parsed[j]
            if k2 == 'ldr' and N2 == n:
                P = L + 4 + imm2
                if 0 <= P <= len(d) - 4:
                    W = int.from_bytes(d[P:P + 4], 'little')
                    T = W + a + 4
                    if 0xbb180 <= T < 0x1dd928:
                        e = d.find(b'\0', T)
                        s = d[T:e].decode('latin1') if e > T else ''
                        resolved[a] = s
                break

    for l in lines:
        m = re.match(r'^\s*([0-9a-f]+):', l)
        if m:
            a = int(m.group(1), 16)
            if a in resolved:
                print('    ; ==> "%s"' % resolved[a][:100])
        print(l)


def find_refs():
    """Scan all of .text for ldr/add pairs and report which strings they use."""
    data = open(SO, 'rb').read()
    out = subprocess.run(['arm-linux-gnueabihf-objdump', '-d', '-M', 'force-thumb',
                          '--no-show-raw-insn', SO],
                         capture_output=True, text=True).stdout
    ldr_re = re.compile(r'^\s*([0-9a-f]+):\s+ldr(?:\.w)?\s+r(\d+), \[pc, #(\d+)\]')
    add_re = re.compile(r'^\s*([0-9a-f]+):\s+add(?:\.w)?\s+r(\d+), pc\b')
    pend = {}
    hits = {}
    for l in out.splitlines():
        m = ldr_re.match(l)
        if m:
            L, n, imm = int(m.group(1), 16), int(m.group(2)), int(m.group(3))
            # Thumb: PC = (insn address + 4) with the low two bits cleared
            pend[n] = ((L + 4) & ~3) + imm
            continue
        m = add_re.match(l)
        if m:
            A, n = int(m.group(1), 16), int(m.group(2))
            P = pend.get(n)
            if P is None or P + 4 > len(data):
                continue
            W = int.from_bytes(data[P:P + 4], 'little')
            T = W + A + 4
            if 0xbb180 <= T < 0x1dd928:
                e = data.find(b'\0', T)
                if e > T:
                    s = data[T:e].decode('latin1')
                    hits.setdefault(s, []).append(A)
    return hits


def do_find():
    hits = find_refs()
    pat = re.compile(sys.argv[3], re.I)
    for s in sorted(hits):
        if pat.search(s):
            print('0x%x  "%s"' % (hits[s][0], s[:110]))
            print('        from: %s' % ' '.join('0x%x' % a for a in hits[s][:8]))


if __name__ == '__main__':
    if len(sys.argv) > 2 and sys.argv[2] == '--find':
        do_find()
    else:
        main()
    main()
