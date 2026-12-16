#!/usr/bin/env python3
"""校验 initramfs 根目录里的 aarch64 ELF 依赖是否齐全。

只读 ELF 头/程序头/动态段，不执行任何目标文件（镜像里的都是 aarch64 代码，
x86 CI 上跑不了），因此可在任何架构的构建机上做静态校验。

检查项：
  1. 所有 ELF 都是 64 位、小端、AArch64（e_machine = 183）；
  2. 动态可执行文件的 PT_INTERP（如 /lib/ld-musl-aarch64.so.1）在镜像里存在；
  3. 每个 DT_NEEDED 的 soname 能在 /lib、/usr/lib（及 64 位变体）里找到，
     且被引用到的库自身也递归满足（遍历所有 ELF 文件即可覆盖）。

用法：
    python3 initfs/elfcheck.py <rootdir>
退出码：0 = 通过；1 = 有缺失/异常（打印明细）。
"""

import os
import struct
import sys

EM_AARCH64 = 183
PT_LOAD, PT_DYNAMIC, PT_INTERP = 1, 2, 3
DT_NULL, DT_NEEDED, DT_STRTAB = 0, 1, 5
LIB_DIRS = ("lib", "usr/lib", "lib64", "usr/lib64", "usr/local/lib")


class Elf(object):
    def __init__(self, path):
        self.path = path
        with open(path, "rb") as fh:
            self.d = fh.read()
        d = self.d
        if d[:4] != b"\x7fELF":
            raise ValueError("不是 ELF 文件")
        if d[4] != 2:
            raise ValueError("不是 64 位 ELF（EI_CLASS=%d）" % d[4])
        if d[5] != 1:
            raise ValueError("不是小端 ELF（EI_DATA=%d）" % d[5])
        self.endian = "<"
        self.e_type, self.e_machine = struct.unpack_from("<HH", d, 16)
        self.e_phoff = struct.unpack_from("<Q", d, 32)[0]
        self.e_phentsize, self.e_phnum = struct.unpack_from("<HH", d, 54)
        self._loads = []
        self._dynamic = None
        self.interp = None
        for i in range(self.e_phnum):
            off = self.e_phoff + i * self.e_phentsize
            p_type = struct.unpack_from("<I", d, off)[0]
            p_offset = struct.unpack_from("<Q", d, off + 8)[0]
            p_vaddr = struct.unpack_from("<Q", d, off + 16)[0]
            p_filesz = struct.unpack_from("<Q", d, off + 32)[0]
            if p_type == PT_LOAD:
                self._loads.append((p_vaddr, p_offset, p_filesz))
            elif p_type == PT_DYNAMIC:
                self._dynamic = (p_offset, p_filesz)
            elif p_type == PT_INTERP:
                self.interp = d[p_offset:p_offset + p_filesz].rstrip(b"\0").decode("utf-8", "replace")

    def _vaddr_to_off(self, addr):
        for vaddr, offset, filesz in self._loads:
            if vaddr <= addr < vaddr + filesz:
                return offset + (addr - vaddr)
        return None

    def needed(self):
        if not self._dynamic:
            return []
        d = self.d
        dyn_off, dyn_sz = self._dynamic
        strtab_addr = None
        raw = []
        for off in range(dyn_off, dyn_off + dyn_sz, 16):
            tag, val = struct.unpack_from("<qQ", d, off)
            if tag == DT_NULL:
                break
            if tag == DT_STRTAB:
                strtab_addr = val
            elif tag == DT_NEEDED:
                raw.append(val)
        if strtab_addr is None:
            return []
        strtab = self._vaddr_to_off(strtab_addr)
        if strtab is None:
            return []
        out = []
        for v in raw:
            end = d.find(b"\0", strtab + v)
            out.append(d[strtab + v:end].decode("utf-8", "replace"))
        return out


def find_lib(root, soname):
    for sub in LIB_DIRS:
        p = os.path.join(root, sub, soname)
        if os.path.exists(p) or os.path.islink(p):
            return p
    return None


def main(argv):
    skip = []
    if "--skip" in argv:
        argv = list(argv)
        while "--skip" in argv:
            i = argv.index("--skip")
            skip.append(argv[i + 1].strip("/"))
            del argv[i:i + 2]
    if len(argv) != 1:
        raise SystemExit("用法：python3 initfs/elfcheck.py [--skip PATH] <rootdir>")
    root = argv[0]
    if not os.path.isdir(root):
        raise SystemExit("elfcheck: 目录不存在：%s" % root)

    errors = []
    elf_count = 0
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for name in sorted(filenames):
            full = os.path.join(dirpath, name)
            if os.path.islink(full):
                continue
            try:
                with open(full, "rb") as fh:
                    if fh.read(4) != b"\x7fELF":
                        continue
            except OSError as exc:
                errors.append("%s：读取失败（%s）" % (full, exc))
                continue
            rel = "/" + os.path.relpath(full, root)
            rel_n = rel.strip("/")
            if any(rel_n == p or rel_n.startswith(p + "/") for p in skip):
                continue
            elf_count += 1
            try:
                elf = Elf(full)
            except ValueError as exc:
                errors.append("%s：%s" % (rel, exc))
                continue
            if elf.e_machine != EM_AARCH64:
                errors.append("%s：e_machine=%d，不是 AArch64(%d)" % (rel, elf.e_machine, EM_AARCH64))
            if elf.interp:
                target = os.path.join(root, elf.interp.lstrip("/"))
                if not os.path.exists(target):
                    errors.append("%s：解释器 %s 在镜像里不存在" % (rel, elf.interp))
            for soname in elf.needed():
                if find_lib(root, soname) is None:
                    errors.append("%s：缺少依赖 %s" % (rel, soname))

    if errors:
        print("elfcheck: %d 个问题" % len(errors), file=sys.stderr)
        for e in errors:
            print("  - " + e, file=sys.stderr)
        return 1
    print("elfcheck: OK（%d 个 aarch64 ELF，依赖齐全）" % elf_count)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
