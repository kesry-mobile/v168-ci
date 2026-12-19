#!/usr/bin/env python3
"""v168-nvram-extract.py -- read the MediaTek NVRAM items the GNSS agent needs,
straight out of the `nvram` partition image.  No Android, no libnvram, no root
needed once the image (or the partition) is readable.

Why this exists
---------------
Android's `mnld` fills `MTK_GPS_INIT_CFG` from the `ap_nvram_gps_config_struct`
NVRAM item (read through libnvram) and from a 16-byte co-clock calibration item.
On a mainline kernel there is no libnvram, so the same data has to come from the
raw partition.  This tool parses the container and prints the items.

Container format (observed on the MT6735T `nvram` partition, 5 MiB, mmcblk0p2)
----------------------------------------------------------------------------
The partition is not FAT: it is an image of the modem's "BinRegion" store.  Each
item is preceded by its *full path* as an ASCII string, e.g.

    ... 42 00 00 00 | "/data/nvram/APCFG/APRDEB/BT_Addr\\0" | <4-byte id/addr> ...

so the item table is recovered by walking the path strings.  Item payloads are
located by content (the GPS item is the one carrying the device node name).

Usage
-----
    v168-nvram-extract.py <image> [--dump DIR]

<image> is a partition image file or a block device (e.g. /dev/mmcblk0p2).
Exit code 0 when the GPS item was found.
"""
import os
import re
import struct
import sys

PREFIX = b"/data/nvram/"
GPS_DEV = b"/dev/stpgps"
GPS_ITEM_LEN = 52

# byte runs that differ between Android's boot announce and the port's
ANN_CHUNKS = [b"\x6f\x3c\x88\x89", b"\x28\x00\x5c\x4a", b"\xc5\x37\x28\x00",
              b"\x5c\x4a\x8f\x65", b"\x88\x89\xa2\x04"]
COC_CLASSIC = bytes.fromhex("594a883fc54f3bbe89d25eba17b7d138")


def read_image(path, limit=64 << 20):
    with open(path, "rb", buffering=0) as f:
        return f.read(limit)


def find_items(data):
    """Every /data/nvram/... path string in the image, in file order."""
    items = []
    for m in re.finditer(re.escape(PREFIX) + rb"[ -~]{1,120}", data):
        end = data.find(b"\x00", m.start())
        items.append((m.start(), data[m.start():end].decode("ascii", "replace")))
    return items


def dump(name, data, off, n, outdir):
    blob = data[off:off + n]
    print("   %-44s @0x%-7x %3d B  %s" % (name, off, len(blob), blob.hex()))
    if outdir:
        os.makedirs(outdir, exist_ok=True)
        with open(os.path.join(outdir, os.path.basename(name) + ".bin"),
                  "wb") as f:
            f.write(blob)
    return blob


def show_gps_item(data, outdir):
    """The APCFG/APRDEB/GPS item = ap_nvram_gps_config_struct."""
    print("\n== GPS configuration item (ap_nvram_gps_config_struct, %d B) =="
          % GPS_ITEM_LEN)
    offs = [m.start() for m in re.finditer(re.escape(GPS_DEV), data)]
    if not offs:
        print("   /dev/stpgps not found -- item stored elsewhere")
        return False
    for off in offs[:4]:
        blob = dump("APCFG/APRDEB/GPS", data, off, GPS_ITEM_LEN, outdir)
        dev = blob.split(b"\x00")[0].decode("ascii", "replace")
        rest = blob[len(blob.split(b"\x00")[0]) + 1:]
        print("       dsp_dev                  = %s" % dev)
        # field guesses: the struct is not public; print both views so the
        # layout can be settled against the announce bytes
        for i in range(0, max(0, len(rest) - 3), 4):
            v = struct.unpack_from("<I", rest, i)[0]
            f = struct.unpack_from("<f", rest, i)[0]
            print("       +%2d (u32) 0x%08x  %-12d (f32) %g"
                  % (i, v, v if v < 2 ** 31 else v - 2 ** 32, f))
    return True


def show_coclock(data):
    print("\n== co-clock calibration items (16 B = C0/C1/initU/lastU floats) ==")
    for name in (b"/md/NVRAM/CALIBRAT/GP00_000", b"/md/NVRAM/CALIBRAT/EL6N_000"):
        i = data.find(name)
        print("   %-30s path string: %s" % (name.decode(),
                                            hex(i) if i >= 0 else "-"))
    for m in re.finditer(re.escape(COC_CLASSIC), data):
        f = struct.unpack("<4f", data[m.start():m.start() + 16])
        print("   payload @0x%x = %s  floats=%s"
              % (m.start(), data[m.start():m.start() + 16].hex(),
                 " ".join("%.6f" % v for v in f)))


def show_announce_runs(data):
    print("\n== announce byte runs (straight and byteswapped) ==")
    for pat in ANN_CHUNKS:
        offs = [m.start() for m in re.finditer(re.escape(pat), data)][:4]
        sw = pat[::-1]
        offs_sw = [m.start() for m in re.finditer(re.escape(sw), data)][:4]
        print("   %s -> %-28s  swapped %s -> %s"
              % (pat.hex(), [hex(o) for o in offs] or "-", sw.hex(),
                 [hex(o) for o in offs_sw] or "-"))


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if not args:
        print(__doc__)
        return 2
    img = args[0]
    outdir = None
    if "--dump" in sys.argv:
        outdir = sys.argv[sys.argv.index("--dump") + 1]
    data = read_image(img)
    print("image %s: %d bytes" % (img, len(data)))

    print("\n== NVRAM item table (path strings) ==")
    items = find_items(data)
    for off, name in items:
        print("   0x%-7x %s" % (off, name))
    print("   (%d items)" % len(items))

    found = show_gps_item(data, outdir)
    show_coclock(data)
    show_announce_runs(data)

    print("\nRESULT=%s" % ("gps-item-found" if found else "gps-item-missing"))
    return 0 if found else 1


if __name__ == "__main__":
    sys.exit(main())
