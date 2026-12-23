#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause-Patent
#
# 把 UEFI 镜像、ESP 镜像、文档和校验和打成一个安装包（zip）。
# 只用标准库。在 CI 上由 .github/workflows/edk2.yml 的 release job 调用；本地也能跑。
#
# 用法：tools/mkrelease.py --pkg <目录，含 boot-uefi-v168.img、esp-v168.img、build-info.txt、
#                                  esp-info.txt> --docs <v168-ci/docs 目录> --out <输出目录>
#
# 目录里应当已经有：
#   boot-uefi-v168.img   UEFI 固件（v168-uefi 产物）
#   esp-v168.img         ESP 分区镜像（v168-esp 产物）
#   build-info.txt       edk2 提交、上游提交、构建时间（v168-uefi 产物）
#   esp-info.txt         edk2 提交、内核构建 run（v168-esp 产物）
# 产出：<输出目录>/v168-uefi-<edk2 短哈希>.zip

import argparse
import hashlib
import os
import re
import sys
import zipfile

MUST_HAVE = ["boot-uefi-v168.img", "esp-v168.img", "build-info.txt"]
# 这些是构建的中间产物和日志，不给安装的人
SKIP = {"boot-info.json", "SILICIUM_UEFI.fd", "V168BootShim.bin", "edk2-build.log"}
DOCS = {"11-uefi-install.md": "INSTALL.md", "10-edk2-port.md": "DESIGN.md"}


def sha256(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--pkg", required=True)
    ap.add_argument("--docs", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    missing = [n for n in MUST_HAVE if not os.path.isfile(os.path.join(args.pkg, n))]
    if missing:
        print("::error::安装包缺少文件：" + ", ".join(missing), file=sys.stderr)
        return 1

    # 版本号 = edk2 提交的前 7 位
    ver = "dev"
    with open(os.path.join(args.pkg, "build-info.txt"), encoding="utf-8") as f:
        m = re.search(r"^edk2:\s+([0-9a-f]+)", f.read(), re.M)
        if m:
            ver = m.group(1)[:7]

    for src, dst in DOCS.items():
        p = os.path.join(args.docs, src)
        if os.path.isfile(p):
            with open(p, "rb") as fi, open(os.path.join(args.pkg, dst), "wb") as fo:
                fo.write(fi.read())
        else:
            print(f"::warning::文档 {p} 不存在，安装包里少一份", file=sys.stderr)

    # 校验和只列两个镜像（安装包里其它的文件是文档和说明）
    lines = []
    for n in MUST_HAVE[:2]:
        lines.append(f"{sha256(os.path.join(args.pkg, n))}  {n}\n")
    with open(os.path.join(args.pkg, "SHA256SUMS"), "w", encoding="utf-8") as f:
        f.writelines(lines)

    readme = [
        "V168 UEFI 安装包",
        "",
        open(os.path.join(args.pkg, "build-info.txt"), encoding="utf-8").read().rstrip(),
        "",
    ]
    esp_info = os.path.join(args.pkg, "esp-info.txt")
    if os.path.isfile(esp_info):
        readme += [open(esp_info, encoding="utf-8").read().rstrip(), ""]
    readme += [
        "内容：",
        "  boot-uefi-v168.img  UEFI 固件：刷 boot 分区，或先 fastboot boot 试运行",
        "  esp-v168.img        ESP 分区镜像（GRUB + 设备树 + 内核）：刷 esp 分区，或写到 TF 卡",
        "  INSTALL.md          安装与回退步骤",
        "  DESIGN.md           设计、驱动清单、已知限制",
        "  SHA256SUMS          两个镜像的校验和",
        "",
        "先读 INSTALL.md。所有驱动都只通过了编译，还没有在真机上验证过。",
        "",
    ]
    with open(os.path.join(args.pkg, "README.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(readme))

    os.makedirs(args.out, exist_ok=True)
    name = os.path.join(args.out, f"v168-uefi-{ver}.zip")
    with zipfile.ZipFile(name, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for fn in sorted(os.listdir(args.pkg)):
            p = os.path.join(args.pkg, fn)
            if os.path.isfile(p) and not fn.endswith(".zip") and fn not in SKIP:
                z.write(p, fn)
    print(f"安装包：{name}（{os.path.getsize(name)} 字节，版本 {ver}）")
    with zipfile.ZipFile(name) as z:
        for i in z.infolist():
            print(f"  {i.filename:<24} {i.file_size:>10} 字节")
    return 0


if __name__ == "__main__":
    sys.exit(main())
