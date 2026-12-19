#!/bin/sh
# build-runtime.sh -- assemble the armhf glibc runtime bundle on the Debian VM.
#
# The phone has no internet, so instead of apt-installing a foreign
# architecture we copy the armhf runtime that already ships with the cross
# toolchain sysroot (/usr/arm-linux-gnueabihf/lib, glibc 2.41).
#
# libmnl.so's DT_NEEDED names are the *bionic* names libc.so / libm.so /
# libstdc++.so, so real symlinks with exactly those names must exist next to
# the glibc sonames (Debian's "libc.so" is a linker script, not a library).
set -e
SRC=/usr/arm-linux-gnueabihf/lib
OUT=/root/armhf
rm -rf "$OUT"
mkdir -p "$OUT"

for f in ld-linux-armhf.so.3 libc.so.6 libm.so.6 libgcc_s.so.1 libstdc++.so.6.0.33; do
	cp "$SRC/$f" "$OUT/$f"
done

ln -sf libc.so.6          "$OUT/libc.so"
ln -sf libm.so.6          "$OUT/libm.so"
ln -sf libstdc++.so.6.0.33 "$OUT/libstdc++.so.6"
ln -sf libstdc++.so.6.0.33 "$OUT/libstdc++.so"

echo "== runtime bundle =="
ls -l "$OUT"

echo "== version =="
"$OUT/ld-linux-armhf.so.3" --version | head -1

tar czf /root/armhf-runtime.tgz -C "$OUT" .
echo "== tarball =="
ls -l /root/armhf-runtime.tgz
