#!/usr/bin/env python3
"""patch-softfp-abi-flag.py -- let a softfp-built .so load in a hard-float
process.

glibc's armhf ld.so refuses to load a shared object whose ELF flags say
"soft-float ABI" (the failure surfaces as "cannot open shared object file"),
which is why the bionic/softfp libm bridge never bound.  The *code* keeps the
softfp calling convention - the flag is metadata only - so reporting the
hard-float flag is enough to get it loaded.

Usage: patch-softfp-abi-flag.py <file.so> [...]   (writes <file>.bak-abi)
"""
import shutil
import struct
import sys

EF_ARM_ABI_FLOAT_SOFT = 0x200
EF_ARM_ABI_FLOAT_HARD = 0x400
E_FLAGS_OFF = 0x24


def main():
    for path in sys.argv[1:]:
        with open(path, "r+b") as f:
            hdr = f.read(64)
            assert hdr[:4] == b"\x7fELF", "%s: not an ELF" % path
            assert hdr[4] == 1 and hdr[18:20] == b"\x28\x00", \
                "%s: not 32-bit ARM" % path
            (flags,) = struct.unpack_from("<I", hdr, E_FLAGS_OFF)
            new = (flags | EF_ARM_ABI_FLOAT_HARD) & ~EF_ARM_ABI_FLOAT_SOFT
            print("%-20s e_flags 0x%08x -> 0x%08x  (soft=%d hard=%d)"
                  % (path, flags, new, bool(flags & EF_ARM_ABI_FLOAT_SOFT),
                     bool(flags & EF_ARM_ABI_FLOAT_HARD)))
            if flags == new:
                continue
            shutil.copy2(path, path + ".bak-abi")
            f.seek(E_FLAGS_OFF)
            f.write(struct.pack("<I", new))


main()
