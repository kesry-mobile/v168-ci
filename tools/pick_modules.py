#!/usr/bin/env python3
"""从 `modules_install` 的输出里挑出 initramfs 需要的模块（含依赖），复制到目标目录。

全部 117 个 .ko 有 292 MiB（带 debug 信息），压进 boot.img 会超 boot 分区上限；
这里按名字挑 + 用 modules.dep 解析依赖，只拷要用的那几个。

用法：python3 tools/pick_modules.py <out/modtree/lib/modules> <out/modules>
"""
import os
import shutil
import subprocess
import sys

# 想要的名字（不带 .ko）
WANT = [
    # 显示：面板驱动 2026-12-20 起内置（defconfig =y + enable 默认 1），不再从 initramfs 加载
    # USB：OTG 角色切换（USB 串口控制台 / adb gadget 都要）
    "usb-conn-gpio",
    # WMT / WiFi / BT / GNSS
    "mtk_stp_wmt_soc",
    "mtk_wmt_wifi_soc",
    "mtk_stp_bt_soc",
    "mtk_wmt_detect",
    # wlan_gen2 2026-12-20 起改回 built-in（CONFIG_MTK_COMBO_WIFI=y），不再是 .ko
    "gnss-mtk-connsys",
    # 触控 / 电池 / 充电 / 按键
    "goodix_ts",
    "mt6328_battery",
    "ncp1854_charger",
    "mtk-kpd-mt6735",
    "mtk-pmic-keys",
]


def main():
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    modroot, outdir = sys.argv[1], sys.argv[2]
    rel = sorted(d for d in os.listdir(modroot)
                 if os.path.isdir(os.path.join(modroot, d)))
    if not rel:
        print("找不到 kernel release 目录：%s" % modroot, file=sys.stderr)
        return 1
    rdir = os.path.join(modroot, rel[0])
    print("kernel release: %s" % rel[0])

    # modules_install 会把模块压成 .ko.zst（CONFIG_MODULE_COMPRESS_ZSTD），
    # 这里两种都收：.ko 直接拷，.ko.zst 用 zstd -d 解出来再拷成 .ko
    paths = {}
    for dirpath, _, files in os.walk(rdir):
        for f in files:
            if f.endswith(".ko"):
                paths[f[:-3]] = os.path.join(dirpath, f)
            elif f.endswith(".ko.zst"):
                paths[f[:-7]] = os.path.join(dirpath, f)

    deps = {}
    depfile = os.path.join(rdir, "modules.dep")
    if os.path.exists(depfile):
        for line in open(depfile):
            if ":" not in line:
                continue
            m, rest = line.split(":", 1)
            deps[os.path.basename(m)[:-3]] = [
                os.path.basename(x)[:-3] for x in rest.split()]

    missing = [n for n in WANT if n not in paths]
    sel = set()
    stack = [n for n in WANT if n in paths]
    while stack:
        n = stack.pop()
        if n in sel:
            continue
        sel.add(n)
        for d in deps.get(n, []):
            if d in paths and d not in sel:
                stack.append(d)

    os.makedirs(outdir, exist_ok=True)
    total = 0
    for n in sorted(sel):
        dst = os.path.join(outdir, n + ".ko")
        src = paths[n]
        if src.endswith(".zst"):
            with open(dst, "wb") as fh:
                subprocess.run(["zstd", "-d", "-c", src], stdout=fh, check=True)
        else:
            shutil.copy2(src, dst)
        total += os.path.getsize(dst)
    print("选中模块 %d 个，共 %.2f MiB" % (len(sel), total / 1048576.0))
    print(" ".join(sorted(sel)))
    if missing:
        print("注意：这些想要的名字没找到（可能改名/没编）：" + " ".join(missing))
    return 0


if __name__ == "__main__":
    sys.exit(main())
