#!/usr/bin/env python3
"""raw 镜像 → Android sparse image（simg），给 `fastboot flash` 用。

格式（libsparse）：
  sparse_header 28 B little-endian: magic 0xed26ff3a | major 1 | minor 0 | file_hdr_sz 28 |
    chunk_hdr_sz 12 | blk_sz 4096 | total_blks | total_chunks | image_checksum 0
  chunk_header 12 B: type (0xCAC1 RAW / 0xCAC3 DONT_CARE / 0xCAC2 FILL) | reserved 0 |
    chunk_sz（块数）| total_sz（**整个 chunk 的大小，含 12 字节 chunk header**）
  ⚠ libsparse 是 `chunk_data_size = total_sz - chunk_hdr_sz`（sparse_read.cpp process_chunk），
    所以 RAW 的 total_sz = n*blk_sz + 12、DONT_CARE 的 total_sz = 12；
    写成「纯数据大小」会让 fastboot 报 `Invalid sparse file format at data block at 40`。
本脚本只用 DONT_CARE（全零块）和 RAW（其余），够快够简单。

用法：python3 tools/raw2simg.py <raw.img> <out.simg> [块大小=4096]
"""
import os
import struct
import sys

SPARSE_MAGIC = 0xED26FF3A
CHUNK_RAW = 0xCAC1
CHUNK_DONT_CARE = 0xCAC3
MAX_CHUNK_BLOCKS = 4096  # 16 MiB / 4 KiB


def convert(src, dst, blk_sz=4096):
    size = os.path.getsize(src)
    if size % blk_sz:
        raise SystemExit("raw 镜像大小 %d 不是 %d 的整数倍" % (size, blk_sz))
    total_blks = size // blk_sz
    chunks = []  # (type, nblocks, data or None)
    with open(src, "rb") as f:
        pending_raw = []  # list of blocks
        pending_zero = 0

        def flush_raw():
            nonlocal pending_raw
            if not pending_raw:
                return
            i = 0
            while i < len(pending_raw):
                part = pending_raw[i:i + MAX_CHUNK_BLOCKS]
                chunks.append((CHUNK_RAW, len(part), b"".join(part)))
                i += MAX_CHUNK_BLOCKS
            pending_raw = []

        def flush_zero():
            nonlocal pending_zero
            if not pending_zero:
                return
            i = 0
            while i < pending_zero:
                n = min(MAX_CHUNK_BLOCKS, pending_zero - i)
                chunks.append((CHUNK_DONT_CARE, n, None))
                i += n
            pending_zero = 0

        while True:
            b = f.read(blk_sz)
            if not b:
                break
            if b == b"\0" * blk_sz:
                flush_raw()
                pending_zero += 1
            else:
                flush_zero()
                pending_raw.append(b)
        flush_raw()
        flush_zero()

    with open(dst, "wb") as f:
        f.write(struct.pack("<IHHHHIIII", SPARSE_MAGIC, 1, 0, 28, 12, blk_sz,
                            total_blks, len(chunks), 0))
        for ctype, n, data in chunks:
            if ctype == CHUNK_RAW:
                f.write(struct.pack("<HHII", ctype, 0, n, n * blk_sz + 12))
                f.write(data)
            else:
                f.write(struct.pack("<HHII", ctype, 0, n, 12))
    print("raw2simg: %s (%d B) -> %s (%d B), %d 块 / %d 块组"
          % (src, size, dst, os.path.getsize(dst), total_blks, len(chunks)))


def main():
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    convert(sys.argv[1], sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 4096)
    return 0


if __name__ == "__main__":
    sys.exit(main())
