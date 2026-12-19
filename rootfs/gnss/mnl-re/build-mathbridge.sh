#!/bin/sh
# build-mathbridge.sh -- build the softfp libm replacement that MTK's closed,
# bionic-linked libmnl.so needs in order to work under the port's hard-float
# glibc runtime.
#
# README (round 86)
# -----------------
# libmnl.so is softfp: doubles cross function boundaries in r0:r1.  glibc armhf
# is hard-float: the same doubles live in d0.  Every libm call the library makes
# therefore returned garbage, the boot announce's calibration block came out
# zero, the firmware ignored the config and the DSP never downloaded its code.
#
# Two facts had to be dealt with on top of the ABI mismatch:
#   1. ld.so refuses to load a .so whose ELF flags say "soft-float ABI" into a
#      hard-float process (it reports "cannot open shared object file"), so the
#      flags are patched afterwards.  The *code* stays softfp; the flag is
#      metadata the loader only uses for that check.
#   2. A wrapper library that calls libm by name resolves back into itself
#      (libsoftfpmath.so is preloaded ahead of libm) and recurses until the
#      stack dies.  The implementations below therefore call nothing at all:
#      they are written from scratch with plain double arithmetic.
#
# Usage on the VM (v168vm), then copy the .so to the phone:
#   sh build-mathbridge.sh
#   scp libsoftfpmath.so root@169.254.100.1:/opt/armhf/
# and run the harness with
#   LD_PRELOAD=/opt/armhf/libsoftfpmath.so:/opt/armhf/libbionicthr.so:/opt/armhf/libbionicshim.so
set -e
cd "$(dirname "$0")"
CC=${CC:-arm-linux-gnueabihf-gcc}
OUT=${OUT:-.}

# softfp ABI, VFP instructions allowed, no libc, no inlining of the calls we
# are replacing; -mabi=aapcs keeps the 8-byte stack alignment the ARM AAPCS
# requires (the hard-float helpers this library may be mixed with need it).
SOFT="-O2 -fPIC -mfloat-abi=softfp -mfpu=vfpv3-d16 -mabi=aapcs -ffreestanding -fno-builtin -fno-stack-protector"

echo "== compiling the bridge =="
$CC $SOFT -c softfp-math.c -o "$OUT/softfp-math.o"
# no libc, but __aeabi_d2lz/__aeabi_l2d come from the *shared* libgcc (its
# armhf build provides the standard softfp EABI helpers)
$CC -shared -nostdlib -o "$OUT/libsoftfpmath.so" "$OUT/softfp-math.o" \
    -lgcc_s -Wl,-rpath,/opt/armhf

echo "== patching the ELF flags so the hard-float loader accepts it =="
python3 patch-softfp-abi-flag.py "$OUT/libsoftfpmath.so"

echo "== self-check binary (run it on the phone: expect OK) =="
# the interpreter must exist in the target runtime
$CC -O1 -fPIC -mfloat-abi=softfp -mfpu=vfpv3-d16 -mabi=aapcs -ffreestanding \
    -fno-builtin -fno-stack-protector -nostdlib \
    -o "$OUT/softfp-mathcheck" softfp-mathcheck.c -L"$OUT" -lsoftfpmath -lgcc_s \
    -Wl,--allow-shlib-undefined -Wl,-rpath,/opt/armhf \
    -Wl,-dynamic-linker,/opt/armhf/ld-linux-armhf.so.3
python3 patch-softfp-abi-flag.py "$OUT/softfp-mathcheck"

echo "== symbols =="
arm-linux-gnueabihf-nm -D --defined-only "$OUT/libsoftfpmath.so" | head -25
ls -l "$OUT/libsoftfpmath.so" "$OUT/softfp-mathcheck"
