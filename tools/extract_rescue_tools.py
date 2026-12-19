#!/usr/bin/env python3
"""从 mt6771 的 rescue-boot.img 里抽出 parted / sgdisk / busybox(mke2fs) 给 V168 的 initramfs 用。

来源（release 资产，固定 sha256）：
  https://github.com/kesry/mainline-linux-mt6771/releases/download/source/rescue-boot.img
  该镜像的 ramdisk 里是静态的 aarch64 二进制：sbin/parted、sbin/sgdisk、bin/busybox(v1.36.1，
  带 mke2fs applet)；我们的 Alpine busybox 没有 mkfs，所以借它来提供 mke2fs。

用法：python3 tools/extract_rescue_tools.py <rescue-boot.img> <outdir>
输出：<outdir>/parted、<outdir>/sgdisk、<outdir>/busybox-mt6771（都是 0755）
"""
import gzip
import os
import struct
import sys

WANT = {
    "sbin/parted": "parted",
    "sbin/sgdisk": "sgdisk",
    "bin/busybox": "busybox-mt6771",
}


def parse_bootimg(d):
    if d[:8] != b"ANDROID!":
        raise SystemExit("不是 Android boot.img（magic=%r）" % d[:8])
    (ks, ka, rs, ra, ss, sa, ta, ps, hv, osv) = struct.unpack("<10I", d[8:48])
    off = ps  # page 1
    off += (ks + ps - 1) // ps * ps  # skip kernel
    rd = d[off:off + rs]
    if rd[:2] == b"\x1f\x8b":
        return gzip.decompress(rd)
    if rd[:4] == b"\x04\x22\x4d\x18":  # lz4 legacy magic
        raise SystemExit("ramdisk 是 lz4（未处理）")
    if rd[:6] == b"\xfd7zXZ\x00":
        raise SystemExit("ramdisk 是 xz（未处理）")
    return rd


def cpio_entries(data):
    off = 0
    while off + 110 <= len(data):
        if data[off:off + 6] not in (b"070701", b"070702"):
            break
        f = [int(data[off + 6 + i * 8: off + 6 + (i + 1) * 8], 16) for i in range(13)]
        mode, size, nsize = f[1], f[6], f[11]
        name = data[off + 110: off + 110 + nsize - 1].decode("utf-8", "replace")
        off = (off + 110 + nsize + 3) & ~3
        body = data[off:off + size]
        off = (off + size + 3) & ~3
        yield name, mode, body
        if name == "TRAILER!!!":
            break


def main():
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    src, outdir = sys.argv[1], sys.argv[2]
    d = open(src, "rb").read()
    cpio = parse_bootimg(d)
    os.makedirs(outdir, exist_ok=True)
    got = {}
    for name, mode, body in cpio_entries(cpio):
        if name in WANT:
            dst = os.path.join(outdir, WANT[name])
            with open(dst, "wb") as fh:
                fh.write(body)
            os.chmod(dst, 0o755)
            got[name] = (dst, len(body))
            print("抽出 %s -> %s (%d 字节)" % (name, dst, len(body)))
    missing = [k for k in WANT if k not in got]
    if missing:
        print("缺少：" + ", ".join(missing), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
