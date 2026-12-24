#!/usr/bin/env python3
"""检查 initramfs.cpio.gz 里有没有必须的文件（CI 用，失败即退出码 1）。

注意：必须真解析 cpio 条目，不能在解压后的字节流里做子串查找——rootfs 的 `init`
脚本里就写着 `/lib/modules/*/usb-conn-gpio.ko` 之类的路径，子串查找会假阳性。

用法：python3 tools/check_initramfs.py out/initramfs.cpio.gz
"""
import fnmatch
import gzip
import sys

REQUIRED = [
    # 面板驱动 2026-12-20 起改成内置（CONFIG_DRM_PANEL_V168_NT35521=y + enable 默认 1），
    # 这样 boot-linux（无 initramfs）启动时也有 fbcon/屏幕日志 —— 不再要求 initramfs 里有 .ko。
    # OTG 角色切换 → musb 进 device → USB 串口控制台能绑上
    # 模块目录名跟内核版本走（initfs/build-prod.sh --kver：7.0.10 的包是 lib/modules/7.0.10/，
    # 7.3.9 的包是 lib/modules/7.3.9/），这里用通配符认任意一层目录。
    "lib/modules/*/usb-conn-gpio.ko",
    # WMT / WiFi / BT / GNSS 用户态 + 固件
    "sbin/wmtctl",
    # busybox 自带的 mke2fs（Alpine 配置 + 静态 + 打开 MKE2FS）
    "bin/mke2fs",
    # 扩容：resize2fs（Alpine e2fsprogs-extra）+ musl 加载器
    "sbin/resize2fs",
    "sbin/e2fsck",
    "sbin/mkfs.ext4",
    "lib/ld-musl-aarch64.so.1",
    "etc/firmware/WMT_SOC.cfg",
]


def cpio_entries(data):
    """遍历 newc cpio，产出 (名字, 数据偏移, 大小)。"""
    off = 0
    while off + 110 <= len(data):
        if data[off:off + 6] not in (b"070701", b"070702"):
            raise SystemExit("不是 newc cpio（偏移 %d 处 magic=%r）" % (off, data[off:off + 6]))
        fields = [int(data[off + 6 + i * 8: off + 6 + (i + 1) * 8], 16) for i in range(13)]
        filesize, namesize = fields[6], fields[11]
        name = data[off + 110: off + 110 + namesize - 1].decode("utf-8", "replace")
        off = (off + 110 + namesize + 3) & ~3
        yield name, off, filesize
        off = (off + filesize + 3) & ~3
        if name == "TRAILER!!!":
            break


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "out/initramfs.cpio.gz"
    with gzip.open(path, "rb") as f:
        data = f.read()
    names = {}
    for name, off, size in cpio_entries(data):
        names[name] = (off, size)
    kos = sorted(n for n in names if n.startswith("lib/modules/") and n.endswith(".ko"))
    print("initramfs 条目数: %d；lib/modules 下 .ko: %d 个" % (len(names), len(kos)))
    for n in kos:
        print("  %s (%d 字节)" % (n, names[n][1]))
    bad = []
    for name in REQUIRED:
        if "*" in name:
            ok = any(fnmatch.fnmatchcase(n, name) and names[n][1] > 0 for n in names)
        else:
            ok = name in names and names[name][1] > 0
        print("initramfs 里有 %s: %s" % (name, ok))
        if not ok:
            bad.append(name)
    if bad:
        print("缺少：" + ", ".join(bad), file=sys.stderr)
        return 1
    print("initramfs 检查通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
