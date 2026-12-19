#!/usr/bin/env python3
"""Find every piece of code that references a given GOT slot of libmnl.so.

The library is compiled with a GOT base in r8 and accesses its globals as
`ldr rN,[pc,#imm]` (pool word = signed offset into the GOT) followed by
`ldr rM,[r8,rN]`.  A pool word can be located by brute force; the instruction
that loads it is `pc`-relative, so for every 4-byte aligned instruction address
A the pool address is (A+4) & ~3 + imm.

usage: xref-got.py <elf> <offset-hex> [...]
"""
import struct
import subprocess
import sys

SO = sys.argv[1]
OFFS = [int(x, 16) for x in sys.argv[2:]]

d = open(SO, "rb").read()

# .text Addr == Off in this library; .rodata too.  Only the region up to the end
# of .text can hold pool words that belong to code.
TEXT_START = 0x4a28
TEXT_END = 0x4a28 + 0xb1cc4


def pool_refs(off):
    """Return [instruction addresses] whose ldr [pc,#imm] resolves to `off`."""
    pat = struct.pack("<I", off)
    pool_addrs = []
    i = d.find(pat, TEXT_START, TEXT_END)
    while i >= 0:
        if i % 4 == 0:
            pool_addrs.append(i)
        i = d.find(pat, i + 1)
    return pool_addrs


def disasm(a, b):
    out = subprocess.run(
        ["arm-linux-gnueabihf-objdump", "-d", "-M", "force-thumb",
         "--no-show-raw-insn", "--start-address=0x%x" % a, "--stop-address=0x%x" % b, SO],
        capture_output=True, text=True).stdout
    return out.splitlines()


for off in OFFS:
    print("=" * 72)
    print("GOT offset 0x%08x  (slot vaddr = r8 + off)" % off)
    pools = pool_refs(off)
    print("  pool words at: %s" % ", ".join("0x%x" % p for p in pools))
    # initial contents of the slot in the file (sections after .rodata use Off = Addr - 0x1000)
    for p in pools:
        print("  pool 0x%x is referenced from:" % p)
        for a in range(max(0, p - 0x600), p + 1, 2):
            if a % 4 and (a & 1) == 0:
                pass
            lines = disasm(a, a + 4) if False else None
        # cheaper: disassemble the whole preceding 0x600 bytes once and filter
        lines = disasm(max(0, p - 0x600), p + 2)
        for l in lines:
            s = l.strip()
            if "[pc, #" not in s:
                continue
            try:
                addr = int(s.split(":")[0], 16)
                imm = int(s.split("[pc, #")[1].split("]")[0])
            except (ValueError, IndexError):
                continue
            # ldr rN,[pc,#imm] -> pool at (A+4)&~3+imm for 4-byte ldr
            base = (addr + 4) & ~3
            if base + imm == p:
                print("      0x%x: %s" % (addr, s.split("\t")[-1]))
    print("  --- code windows around each pool ---")
    for p in pools:
        for l in disasm(max(0, p - 0x120), p):
            print("      " + l)
