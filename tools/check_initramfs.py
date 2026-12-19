#!/usr/bin/env python3
"""检查 initramfs.cpio.gz 里有没有必须的文件（CI 用，失败即退出码 1）。

用法：python3 tools/check_initramfs.py out/initramfs.cpio.gz
"""
import gzip
import sys

REQUIRED = [
    # 面板 → DRM/DSI → fbcon（屏幕上的内核日志）
    "lib/modules/7.0.10/panel-v168-nt35521.ko",
    # OTG 角色切换 → musb 进 device → USB 串口控制台能绑上
    "lib/modules/7.0.10/usb-conn-gpio.ko",
    # WMT / WiFi / BT / GNSS 用户态 + 固件
    "sbin/wmtctl",
    "vendor/firmware/WMT_SOC.cfg",
]


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "out/initramfs.cpio.gz"
    with gzip.open(path, "rb") as f:
        data = f.read()
    bad = []
    for name in REQUIRED:
        ok = name.encode() in data
        print("initramfs 里有 %s: %s" % (name, ok))
        if not ok:
            bad.append(name)
    n = data.count(b"lib/modules/7.0.10/")
    print("initramfs 里 lib/modules/7.0.10/ 条目数: %d" % n)
    if bad:
        print("缺少：" + ", ".join(bad), file=sys.stderr)
        return 1
    print("initramfs 检查通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
