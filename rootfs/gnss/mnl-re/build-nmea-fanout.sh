#!/bin/sh
# Build v168-nmea-fanout for armhf.
#
# Deliberately *static* and free of any MTK/Android dependency: this process only
# moves bytes, so it needs no bionic shims, no bundled loader and no library
# path games -- it runs on a glibc image and on musl (postmarketOS) alike.
#
# On the build host (VM):
#     CC=arm-linux-gnueabihf-gcc tools/mnl-re/build-nmea-fanout.sh
set -e
CC=${CC:-arm-linux-gnueabihf-gcc}
cd "$(dirname "$0")"
# the helper block is shared with the daemon build, so a few of its functions are
# legitimately unused here
$CC -static -O2 -Wall -Wno-unused-function -Wno-unused-variable \
    -o v168-nmea-fanout v168-nmea-fanout.c
ls -l v168-nmea-fanout
md5sum v168-nmea-fanout
