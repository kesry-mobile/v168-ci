#!/usr/bin/env python3
"""V168 Android boot image (boot.img) 解包 / 打包 / 信息查看工具。

只用标准库；兼容 header v0，能识别并保留 v1/v2 的额外字段。
布局（AOSP mkbootimg）：
    header page | kernel(pad) | ramdisk(pad) | second(pad) | recovery_dtbo | dtb
每个段都按 page_size 对齐（v2 的 dtb 段紧跟其后）。

用法:
    bootimg.py info   <boot.img>
    bootimg.py unpack <boot.img> <outdir> [--decompress]
    bootimg.py pack   <indir> <out.img> [--kernel-addr ADDR] [--bootopt S]
"""

import argparse
import json
import os
import struct
import sys
import zlib

MAGIC = b"ANDROID!"
FDT_MAGIC = b"\xd0\x0d\xfe\xed"

HDR_FMT_V0 = "<8s10I16s512s32s1024s"


def align(n, page):
    return (n + page - 1) // page * page


def read_header(data):
    """解析 boot image header（至少 v0 的 608 字节）。"""
    if len(data) < 608 or data[:8] != MAGIC:
        raise ValueError("不是 Android boot image（magic 不符）")
    (magic, kernel_size, kernel_addr, ramdisk_size, ramdisk_addr,
     second_size, second_addr, tags_addr, page_size, header_version,
     os_version, name, cmdline, img_id, extra_cmdline) = struct.unpack_from(HDR_FMT_V0, data, 0)

    if page_size < 512 or page_size & (page_size - 1):
        raise ValueError("page_size 非法: %d" % page_size)

    hdr = {
        "magic": magic.decode("ascii", "replace"),
        "kernel_size": kernel_size,
        "kernel_addr": "0x%08x" % kernel_addr,
        "ramdisk_size": ramdisk_size,
        "ramdisk_addr": "0x%08x" % ramdisk_addr,
        "second_size": second_size,
        "second_addr": "0x%08x" % second_addr,
        "tags_addr": "0x%08x" % tags_addr,
        "page_size": page_size,
        "header_version": header_version,
        "os_version": "0x%08x" % os_version,
        "name": name.split(b"\0")[0].decode("utf-8", "replace"),
        "cmdline": cmdline.split(b"\0")[0].decode("utf-8", "replace"),
        "id": img_id.hex(),
        "extra_cmdline_hex": extra_cmdline.hex(),
    }

    if header_version >= 1:
        # v1 起在 page_size 偏移处追加：recovery_dtbo_size / offset(8) / header_size
        base = 1632
        if len(data) >= base + 16:
            hdr["recovery_dtbo_size"] = struct.unpack_from("<I", data, base)[0]
            hdr["recovery_dtbo_offset"] = struct.unpack_from("<Q", data, base + 4)[0]
            hdr["header_size"] = struct.unpack_from("<I", data, base + 12)[0]
    if header_version >= 2:
        base = 1648
        if len(data) >= base + 12:
            hdr["dtb_size"] = struct.unpack_from("<I", data, base)[0]
            hdr["dtb_addr"] = "0x%08x" % struct.unpack_from("<Q", data, base + 4)[0]
    return hdr


def parse_bootopt(cmdline):
    """从 cmdline 取 bootopt=<SM>,<bootloader>,<kernel> 三段。"""
    for tok in cmdline.split():
        if tok.startswith("bootopt="):
            parts = tok[len("bootopt="):].split(",")
            return parts if len(parts) == 3 else None
    return None


def find_fdt(area):
    """在 kernel 区域里找完整、可信的 dtb。返回 [(offset, size, version)]。"""
    out, i = [], 0
    while True:
        i = area.find(FDT_MAGIC, i)
        if i < 0:
            break
        if i + 40 <= len(area):
            total = struct.unpack_from(">I", area, i + 4)[0]
            version = struct.unpack_from(">I", area, i + 20)[0]
            last_comp = struct.unpack_from(">I", area, i + 24)[0]
            ok = (16 <= version <= 17 and last_comp in (16, 17)
                  and 40 <= total <= len(area) - i)
            if ok:
                out.append((i, total, version))
                i += total
                continue
        i += 1
    return out


def detect_compression(blob, base=0):
    """返回 (名称, 偏移)。强魔数优先，gzip 额外做一次解压校验。"""
    strong = [
        ("gzip", b"\x1f\x8b\x08"),
        ("xz", b"\xfd\x37\x7a\x58\x5a\x00"),
        ("zstd", b"\x28\xb5\x2f\xfd"),
        ("lz4", b"\x04\x22\x4d\x18"),
        ("bzip2", b"BZh"),
    ]
    for name, m in strong:
        p = blob.find(m)
        if p < 0:
            continue
        if name == "gzip":
            try:
                img, _ = gunzip_stream(blob[p:])
                if len(img) > 4096:
                    return (name, p)
            except Exception:
                continue
        return (name, p)
    p = blob.find(b"\x5d\x00\x00")
    return ("lzma", p) if p >= 0 else None


def gunzip_stream(data):
    """解压从 data 开头开始的 gzip 流，返回 (bytes, 消耗长度)。"""
    d = zlib.decompressobj(16 + zlib.MAX_WBITS)
    out = d.decompress(data)
    out += d.flush()
    used = len(data) - len(d.unused_data)
    return out, used


def unpack(img_path, outdir, decompress=False):
    data = open(img_path, "rb").read()
    hdr = read_header(data)
    page = hdr["page_size"]

    k_off = page
    r_off = k_off + align(hdr["kernel_size"], page)
    s_off = r_off + align(hdr["ramdisk_size"], page)

    os.makedirs(outdir, exist_ok=True)
    json.dump(hdr, open(os.path.join(outdir, "header.json"), "w"), indent=2, ensure_ascii=False)
    open(os.path.join(outdir, "cmdline.txt"), "w").write(hdr["cmdline"] + "\n")

    bootopt = parse_bootopt(hdr["cmdline"])
    report = {"header": hdr, "bootopt": bootopt,
              "layout": {"kernel_off": k_off, "ramdisk_off": r_off, "second_off": s_off}}
    if bootopt:
        sm, bl, kern = bootopt
        kaddr = int(hdr["kernel_addr"], 16)
        report["bootopt_detail"] = {
            "secure_monitor": sm, "bootloader": bl, "kernel": kern,
            "kernel_64bit": kern.startswith("64"),
            "kernel_addr_512k_aligned": kaddr % 0x80000 == 0,
        }

    kernel = data[k_off:k_off + hdr["kernel_size"]]
    open(os.path.join(outdir, "kernel.zImage"), "wb").write(kernel)
    zinfo = {"size": len(kernel)}
    if len(kernel) >= 0x30:
        zinfo["zimage_magic_0x24"] = "0x%08x" % struct.unpack_from("<I", kernel, 0x24)[0]
        zinfo["zimage_field_0x28"] = "0x%08x" % struct.unpack_from("<I", kernel, 0x28)[0]
        zinfo["zimage_end_0x2c"] = "0x%08x" % struct.unpack_from("<I", kernel, 0x2c)[0]
    comp = detect_compression(kernel)
    if comp:
        zinfo["compression"] = comp[0]
        zinfo["compression_offset"] = comp[1]
    dtbs = find_fdt(kernel)
    zinfo["appended_dtbs"] = [{"offset": o, "size": s, "version": v} for o, s, v in dtbs]
    report["kernel"] = zinfo

    if dtbs:
        os.makedirs(os.path.join(outdir, "dtb"), exist_ok=True)
        for n, (o, s, v) in enumerate(dtbs):
            open(os.path.join(outdir, "dtb", "dtb%d.dtb" % n), "wb").write(kernel[o:o + s])

    ramdisk = data[r_off:r_off + hdr["ramdisk_size"]]
    open(os.path.join(outdir, "ramdisk.bin"), "wb").write(ramdisk)
    rcomp = detect_compression(ramdisk)
    report["ramdisk"] = {"size": len(ramdisk),
                         "compression": rcomp[0] if rcomp else "none",
                         "compression_offset": rcomp[1] if rcomp else None}

    if hdr["second_size"]:
        second = data[s_off:s_off + hdr["second_size"]]
        open(os.path.join(outdir, "second.bin"), "wb").write(second)
        report["second"] = {"size": len(second)}

    if decompress and comp:
        payload = kernel[comp[1]:]
        try:
            if comp[0] == "gzip":
                img, used = gunzip_stream(payload)
                open(os.path.join(outdir, "Image.bin"), "wb").write(img)
                report["kernel"]["decompressed_size"] = len(img)
                ver = img.find(b"Linux version ")
                if ver >= 0:
                    end = img.find(b"\n", ver)
                    report["kernel"]["version_string"] = img[ver:end].decode("utf-8", "replace")
                report["kernel"]["decompressed_used"] = used
        except Exception as e:  # noqa: BLE001
            report["kernel"]["decompress_error"] = str(e)

    json.dump(report, open(os.path.join(outdir, "unpack.json"), "w"), indent=2, ensure_ascii=False)
    return report


def pack(indir, out_path, kernel_addr=None, bootopt=None):
    hdr = json.load(open(os.path.join(indir, "header.json")))
    page = hdr["page_size"]
    kernel = open(os.path.join(indir, "kernel.zImage"), "rb").read()
    ramdisk = open(os.path.join(indir, "ramdisk.bin"), "rb").read() if os.path.exists(
        os.path.join(indir, "ramdisk.bin")) else b""
    second = open(os.path.join(indir, "second.bin"), "rb").read() if os.path.exists(
        os.path.join(indir, "second.bin")) else b""

    if kernel_addr is not None:
        hdr["kernel_addr"] = "0x%08x" % kernel_addr
    cmdline = hdr["cmdline"]
    if bootopt:
        # bootopt 放最前面：与 stock boot.img 的 cmdline 顺序一致，preloader/LK 解析更稳。
        toks = [t for t in cmdline.split() if not t.startswith("bootopt=")]
        cmdline = " ".join(["bootopt=" + bootopt] + toks)

    name = hdr["name"].encode()[:15].ljust(16, b"\0")
    cmdline_b = cmdline.encode()[:511].ljust(512, b"\0")
    extra = bytes.fromhex(hdr["extra_cmdline_hex"])[:1024].ljust(1024, b"\0")
    img_id = bytes.fromhex(hdr["id"])[:32].ljust(32, b"\0")

    v0 = struct.pack(
        HDR_FMT_V0,
        MAGIC,
        len(kernel), int(hdr["kernel_addr"], 16),
        len(ramdisk), int(hdr["ramdisk_addr"], 16),
        len(second), int(hdr["second_addr"], 16),
        int(hdr["tags_addr"], 16), page, hdr["header_version"],
        int(hdr["os_version"], 16), name, cmdline_b, img_id, extra,
    )
    v1v2 = b""
    if hdr["header_version"] >= 1:
        v1v2 += struct.pack("<IQI", hdr.get("recovery_dtbo_size", 0),
                            hdr.get("recovery_dtbo_offset", 0), 0)
        if hdr["header_version"] >= 2:
            v1v2 += struct.pack("<IQ", hdr.get("dtb_size", 0),
                                int(hdr.get("dtb_addr", "0x0"), 16))

    out = v0 + v1v2
    out = out.ljust(page, b"\0")
    out += kernel + b"\0" * (align(len(kernel), page) - len(kernel))
    out += ramdisk + b"\0" * (align(len(ramdisk), page) - len(ramdisk))
    out += second + b"\0" * (align(len(second), page) - len(second)) if second else b""

    open(out_path, "wb").write(out)
    return {"out": out_path, "size": len(out), "kernel_size": len(kernel),
            "ramdisk_size": len(ramdisk), "cmdline": cmdline,
            "kernel_addr": hdr["kernel_addr"]}


def main(argv):
    ap = argparse.ArgumentParser(description="V168 boot.img 解包/打包")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_info = sub.add_parser("info", help="查看 header 与 bootopt")
    p_info.add_argument("image")

    p_un = sub.add_parser("unpack", help="解包到目录")
    p_un.add_argument("image")
    p_un.add_argument("outdir")
    p_un.add_argument("--decompress", action="store_true", help="解压内核镜像并提取版本字符串")

    p_pk = sub.add_parser("pack", help="按目录内容重新打包")
    p_pk.add_argument("indir")
    p_pk.add_argument("out")
    p_pk.add_argument("--kernel-addr", type=lambda s: int(s, 0), default=None)
    p_pk.add_argument("--bootopt", default=None, help="如 64S3,32N2,64N2")

    args = ap.parse_args(argv)
    if args.cmd == "info":
        hdr = read_header(open(args.image, "rb").read())
        info = {"header": hdr, "bootopt": parse_bootopt(hdr["cmdline"])}
        print(json.dumps(info, indent=2, ensure_ascii=False))
    elif args.cmd == "unpack":
        rep = unpack(args.image, args.outdir, args.decompress)
        print(json.dumps(rep, indent=2, ensure_ascii=False))
    elif args.cmd == "pack":
        print(json.dumps(pack(args.indir, args.out, args.kernel_addr, args.bootopt),
                         indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main(sys.argv[1:])
