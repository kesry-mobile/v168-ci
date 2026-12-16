#!/usr/bin/env python3
"""把目录树打包成确定性的 cpio `newc` 归档（写 stdout）。

为什么不用系统 `cpio`：CI 与开发机上都不一定装了 cpio，而且自己写才能保证
「同样的输入 → 同样的字节」：固定的 mtime / uid / gid、按路径排序、inode 序号
按排序结果递增，因此 initramfs 可复现、可做 sha256 校验。

用法：
    python3 initfs/mkcpio.py <rootdir> > initramfs.cpio
    python3 initfs/mkcpio.py <rootdir> | gzip -9 -n > initramfs.cpio.gz

    # 只看目录里会打进镜像的条目（调试用）
    python3 initfs/mkcpio.py <rootdir> --list

可选：
    --mtime SECONDS   固定 mtime（默认取环境变量 SOURCE_DATE_EPOCH，否则 0）
    --list            不输出归档，只按打包顺序打印条目
"""

import argparse
import os
import stat
import sys

NEWC_MAGIC = b"070701"
TRAILER_NAME = "TRAILER!!!"


def _meta(mode, ino, mtime, nlink=1, rdevmajor=0, rdevminor=0):
    return {
        "ino": ino,
        "mode": mode,
        "uid": 0,
        "gid": 0,
        "nlink": nlink,
        "mtime": mtime,
        "rdevmajor": rdevmajor,
        "rdevminor": rdevminor,
    }


def cpio_entry(name, meta, data=b""):
    """构造一个 newc 条目（110 字节头 + 名字 + 数据，均按 4 字节对齐）。"""
    name_b = name.encode() + b"\0"
    fields = (
        meta["ino"], meta["mode"], meta["uid"], meta["gid"], meta["nlink"],
        meta["mtime"], len(data), 0, 0, meta["rdevmajor"], meta["rdevminor"],
        len(name_b), 0,
    )
    header = NEWC_MAGIC + b"".join(b"%08x" % f for f in fields)
    assert len(header) == 110, len(header)
    name_pad = b"\0" * ((4 - (len(header) + len(name_b)) % 4) % 4)
    data_pad = b"\0" * ((4 - len(data) % 4) % 4)
    return header + name_b + name_pad + data + data_pad


def trailer(ino, mtime):
    return cpio_entry(TRAILER_NAME, _meta(0, ino, mtime))


def collect_paths(root):
    """返回 (相对路径列表)，目录排在自身子项之前，整体按路径排序。"""
    rels = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        filenames.sort()
        for name in dirnames + filenames:
            full = os.path.join(dirpath, name)
            rels.append(os.path.relpath(full, root))
    rels.sort()
    return rels


def build(root, mtime, out=None, list_only=False):
    ino = 1
    written = 0

    def emit(name, st_mode, data=b"", rdevmajor=0, rdevminor=0, nlink=1):
        nonlocal ino, written
        meta = _meta(st_mode, ino, mtime, nlink=nlink, rdevmajor=rdevmajor, rdevminor=rdevminor)
        ino += 1
        written += 1
        if list_only:
            out.append(name)
        return cpio_entry(name, meta, data)

    chunks = []
    # 根目录自身（"."），cpio 约定
    chunk = emit(".", stat.S_IFDIR | 0o755, nlink=2)
    if not list_only:
        chunks.append(chunk)

    for rel in collect_paths(root):
        full = os.path.join(root, rel)
        st = os.lstat(full)
        mode = st.st_mode & 0o7777
        if stat.S_ISLNK(st.st_mode):
            chunk = emit(rel, stat.S_IFLNK | 0o777, os.readlink(full).encode())
        elif stat.S_ISDIR(st.st_mode):
            chunk = emit(rel, stat.S_IFDIR | mode, nlink=2)
        elif stat.S_ISREG(st.st_mode):
            with open(full, "rb") as fh:
                chunk = emit(rel, stat.S_IFREG | mode, fh.read())
        elif stat.S_ISCHR(st.st_mode) or stat.S_ISBLK(st.st_mode):
            major = os.major(st.st_rdev)
            minor = os.minor(st.st_rdev)
            kind = stat.S_IFCHR if stat.S_ISCHR(st.st_mode) else stat.S_IFBLK
            chunk = emit(rel, kind | mode, rdevmajor=major, rdevminor=minor)
        elif stat.S_ISFIFO(st.st_mode):
            chunk = emit(rel, stat.S_IFIFO | mode)
        else:
            raise SystemExit("mkcpio: 不支持的条目类型：%s" % rel)
        if not list_only:
            chunks.append(chunk)

    if not list_only:
        chunks.append(trailer(ino, mtime))
        sys.stdout.buffer.write(b"".join(chunks))
        sys.stdout.buffer.flush()
    return written


def main(argv):
    ap = argparse.ArgumentParser(description="确定性地打包 cpio newc 归档到 stdout")
    ap.add_argument("rootdir", help="要打包的根目录（其内容会成为 initramfs 的 /）")
    ap.add_argument("--mtime", type=int, default=None, help="固定 mtime（默认 SOURCE_DATE_EPOCH 或 0）")
    ap.add_argument("--list", action="store_true", help="只打印条目顺序，不输出归档")
    args = ap.parse_args(argv)

    if not os.path.isdir(args.rootdir):
        raise SystemExit("mkcpio: 目录不存在：%s" % args.rootdir)
    mtime = args.mtime
    if mtime is None:
        mtime = int(os.environ.get("SOURCE_DATE_EPOCH", "0"))

    out = []
    n = build(args.rootdir, mtime, out=out, list_only=args.list)
    if args.list:
        print("\n".join(out))
        print("# %d 个条目（含 \".\"，不含 TRAILER）" % n, file=sys.stderr)


if __name__ == "__main__":
    main(sys.argv[1:])
