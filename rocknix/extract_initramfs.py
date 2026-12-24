#!/usr/bin/env python3
"""从 ROCKNIX 官方 KERNEL（arm64 Image）里抽出内嵌的 initramfs，写成 initramfs.cpio.gz。

ROCKNIX 的内核包用 CONFIG_INITRAMFS_SOURCE 把 initramfs（busybox 的 init、e2fsck、启动画面）内嵌进
内核镜像，并按 CONFIG_INITRAMFS_COMPRESSION_GZIP 压成一个 gzip 流（H700 / RK3399 / SDM845 等 aarch64
设备的 linux.aarch64.conf 都是这样）。V168 不内嵌：boot.img 的 ramdisk 段放外置 initramfs，由 zimage64
shim 通过 DTB 的 /chosen/linux,initrd-start,end 交给内核，所以要先把它从官方 KERNEL 里取出来。

做法：在 Image 里逐个试 gzip magic（1f 8b 08）。解出来以 "070701"（cpio newc）开头、能一路解析到
TRAILER!!! 的那一个就是 initramfs；Image 里另一个 gzip 流是 IKCONFIG（内核自己的 .config，纯文本）。

用法：python3 rocknix/extract_initramfs.py <KERNEL> <out.cpio.gz> [--expect-initramfs]
退出码：0 = 找到并写出；1 = 参数错误；2 = 没找到
"""
import argparse
import gzip
import struct
import sys
import zlib

CPIO_MAGIC = b"070701"
CPIO_TRAILER = b"TRAILER!!!"


def parse_newc(data):
    """按 newc 格式走一遍，返回 (条目名列表, 归档结束偏移)；不是完整归档就返回 None。"""
    names = []
    pos = 0
    while pos + 110 <= len(data):
        if data[pos:pos + 6] != CPIO_MAGIC:
            return None
        fields = []
        for k in range(13):
            chunk = data[pos + 6 + k * 8:pos + 14 + k * 8]
            if len(chunk) != 8:
                return None
            try:
                fields.append(int(chunk, 16))
            except ValueError:
                return None
        filesize, namesize = fields[6], fields[11]
        name = data[pos + 110:pos + 110 + namesize - 1]
        pos = (pos + 110 + namesize + 3) & ~3
        if name == CPIO_TRAILER:
            return names, pos
        names.append(name.decode("utf-8", "replace"))
        pos = (pos + filesize + 3) & ~3
    return None


def find_initramfs(image):
    """返回 (cpio 字节, gzip 流在 Image 里的偏移, 条目名列表)。"""
    magic = b"\x1f\x8b\x08"
    off = image.find(magic)
    while off != -1:
        try:
            d = zlib.decompressobj(31)  # 31 = zlib 头 + gzip 封装
            plain = d.decompress(image[off:])
            plain += d.flush()
        except zlib.error:
            plain = b""
        if plain[:6] == CPIO_MAGIC:
            parsed = parse_newc(plain)
            if parsed is not None:
                names, end = parsed
                return plain[:end], off, names
        off = image.find(magic, off + 1)
    return None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("kernel", help="ROCKNIX 官方 KERNEL（arm64 Image）")
    ap.add_argument("out", help="输出的 initramfs.cpio.gz")
    args = ap.parse_args()

    with open(args.kernel, "rb") as f:
        image = f.read()
    found = find_initramfs(image)
    if found is None:
        print("extract_initramfs: 在 %s 里没找到内嵌的 initramfs（gzip 流 + cpio）" % args.kernel,
              file=sys.stderr)
        return 2
    cpio, off, names = found
    print("extract_initramfs: gzip 流在偏移 %d，cpio %d 字节，%d 个条目" % (off, len(cpio), len(names)))
    for name in names:
        print("  " + name)
    for must in ("init", "usr/bin/busybox"):
        if must.encode() not in [n.encode() for n in names]:
            print("extract_initramfs: cpio 里没有 %s，不像 ROCKNIX 的 initramfs" % must, file=sys.stderr)
            return 2
    # mtime=0：同一份官方包每次抽出来的 gz 完全一样
    with open(args.out, "wb") as f:
        f.write(gzip.compress(cpio, compresslevel=9, mtime=0))
    print("extract_initramfs: 已写出 %s" % args.out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
