#!/usr/bin/env python3
"""把 FDT(dtb) 反编译成 DTS 文本。

不依赖 dtc，纯 Python 实现；输出风格尽量贴近 dtc（属性值按字符串/cells/字节数组分类）。
由于本工作区没有 gcc/dtc，这里用自带实现；日后有 dtc 环境时可用 `dtc -I dtb -O dts` 交叉校验。

用法:
    dtb2dts.py <file.dtb> [-o out.dts]
"""

import argparse
import struct
import sys

FDT_MAGIC = 0xD00DFEED

BEGIN_NODE, END_NODE, PROP, NOP, END = 1, 2, 3, 4, 9


def esc(s):
    return (s.replace("\\", "\\\\").replace('"', '\\"')
            .replace("\n", "\\n").replace("\t", "\\t"))


def is_string(value):
    """dtc 风格判断：以 \0 结尾、且每一段都是可打印字符串（允许多个字符串）。"""
    if not value or not value.endswith(b"\0"):
        return False
    for part in value.split(b"\0")[:-1]:
        if len(part) == 0:      # dtc 的 util_is_printable_string 要求每段非空
            return False
        for b in part:
            if b not in (0x09, 0x0A, 0x0D) and (b < 0x20 or b > 0x7E):
                return False
    return True


def fmt_value(value):
    if len(value) == 0:
        return None
    if is_string(value):
        parts = value.split(b"\0")[:-1]
        return ", ".join('"%s"' % esc(p.decode("utf-8", "replace")) for p in parts)
    if len(value) % 4 == 0:
        cells = struct.unpack(">%dI" % (len(value) // 4), value)
        return "<%s>" % " ".join("0x%x" % c for c in cells)
    return "[%s]" % " ".join("%02x" % b for b in value)


def parse_dtb(data):
    if len(data) < 40 or struct.unpack_from(">I", data, 0)[0] != FDT_MAGIC:
        raise ValueError("不是 FDT/DTB 文件")
    (magic, totalsize, off_struct, off_strings, off_rsvmap,
     version, last_comp, boot_cpuid, size_strings, size_struct) = struct.unpack_from(">10I", data, 0)
    strings = data[off_strings:off_strings + size_strings]
    struct_end = off_struct + size_struct

    def get_name(off):
        end = strings.find(b"\0", off)
        return strings[off:end].decode("utf-8", "replace")

    def get_str(blob, off):
        end = blob.find(b"\0", off)
        return blob[off:end].decode("utf-8", "replace")

    # memory reservation block
    reserv = []
    p = off_rsvmap
    while p + 16 <= len(data):
        addr, size = struct.unpack_from(">QQ", data, p)
        if addr == 0 and size == 0:
            break
        reserv.append((addr, size))
        p += 16

    # structure block
    pos = off_struct
    root_name = None
    stack = []
    nodes = []  # list of dicts; nodes[0] is root
    while pos < struct_end:
        tok = struct.unpack_from(">I", data, pos)[0]
        pos += 4
        if tok == BEGIN_NODE:
            end = data.find(b"\0", pos)
            name = data[pos:end].decode("utf-8", "replace")
            pos = (end + 4) & ~3
            node = {"name": name, "props": [], "children": []}
            if stack:
                stack[-1]["children"].append(node)
            else:
                root_name = name
                nodes.append(node)
            stack.append(node)
        elif tok == END_NODE:
            stack.pop()
        elif tok == PROP:
            ln, nameoff = struct.unpack_from(">II", data, pos)
            pos += 8
            value = data[pos:pos + ln]
            pos = (pos + ln + 3) & ~3
            stack[-1]["props"].append((get_name(nameoff), value))
        elif tok == NOP:
            pass
        elif tok == END:
            break
        else:
            raise ValueError("未知 token %d @%d" % (tok, pos - 4))
    if root_name is None:
        raise ValueError("没有根节点")
    return {"version": version, "reserv": reserv, "root": nodes[0],
            "boot_cpuid": boot_cpuid, "size": totalsize}


def node_label(node):
    return "/" if node["name"] == "" else node["name"]


def emit(node, indent, out):
    pad = "\t" * indent
    out.append("%s%s {" % (pad, node_label(node)))
    for name, value in node["props"]:
        v = fmt_value(value)
        if v is None:
            out.append("%s\t%s;" % (pad, name))
        else:
            out.append("%s\t%s = %s;" % (pad, name, v))
    for child in node["children"]:
        emit(child, indent + 1, out)
    out.append("%s};" % pad)


def to_dts(dtb_path):
    data = open(dtb_path, "rb").read()
    parsed = parse_dtb(data)
    out = ["/dts-v1/;", ""]
    for addr, size in parsed["reserv"]:
        out.append("/memreserve/ 0x%x 0x%x;" % (addr, size))
    if parsed["reserv"]:
        out.append("")
    emit(parsed["root"], 0, out)
    return "\n".join(out) + "\n"


def main(argv):
    ap = argparse.ArgumentParser(description="dtb → dts 反编译（纯 Python）")
    ap.add_argument("dtb")
    ap.add_argument("-o", "--output", default=None)
    args = ap.parse_args(argv)
    text = to_dts(args.dtb)
    if args.output:
        open(args.output, "w").write(text)
        print("wrote", args.output, len(text), "bytes")
    else:
        sys.stdout.write(text)


if __name__ == "__main__":
    main(sys.argv[1:])
