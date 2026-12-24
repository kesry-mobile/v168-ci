#!/usr/bin/env python3
"""核对编出来的内核 .config 是否满足 ROCKNIX（V168 移植版）的要求。

背景：ROCKNIX 的 initramfs 在任何模块可用之前就要挂根（ext4 分区 → zstd squashfs）、之后 systemd 还要用
overlayfs 挂 /tmp/cores 等，所以有一批选项必须内置；另有一批设备驱动和协议栈只要编出来（=y 或 =m）就行。
kernel 分支 v168-rocknix-7.0.10 的 v168_defconfig 负责把这些选项配上，这个脚本在 CI 里编完内核后读
kbuild/.config 做最终核对，防止以后改 defconfig 时把它们弄丢。

用法：python3 rocknix/check_kernel_config.py <.config>
退出码：0 = 全部满足；1 = 参数错误；2 = 有不满足的项（逐条打印）
"""
import argparse
import sys

# initramfs / 早期启动要用，必须在内核里（=y）
MUST_BE_Y = [
    # initramfs：外置 initramfs 本身
    "BLK_DEV_INITRD",
    "RD_GZIP",
    # initramfs：/dev、/proc、/sys、/run、tmpfs
    "DEVTMPFS",
    "TMPFS",
    "PROC_FS",
    "SYSFS",
    # initramfs：boot=FOLDER=LABEL=rocknix disk=FOLDER=LABEL=rocknix 所在的 linux 分区
    "MMC",
    "MMC_BLOCK",
    "MMC_MTK",
    "MSDOS_PARTITION",
    "EFI_PARTITION",
    "EXT4_FS",
    # initramfs：/flash/SYSTEM 是 zstd 压缩的 squashfs，loop 挂载
    "BLK_DEV_LOOP",
    "SQUASHFS",
    "SQUASHFS_ZSTD",
    "ZSTD_DECOMPRESS",
    # systemd：/tmp/cores 等 tmp-*.mount 是 overlay
    "OVERLAY_FS",
    # PortMaster / udevil / AppImage 要用 /dev/fuse；fuse 是 misc 设备，没有 modalias 让 udev 按需加载
    "FUSE_FS",
    # ROCKNIX 参考配置内置的文件系统（U 盘 / TF 卡）
    "VFAT_FS",
    "EXFAT_FS",
    "NTFS3_FS",
    # 启动画面 / 控制台：initramfs 的 rocknix-splash、setfont 写 /dev/fb0
    "FRAMEBUFFER_CONSOLE",
    "DRM",
    "DRM_MEDIATEK",
    "DRM_PANEL_V168_NT35521",
    # 输入：sway(libinput)、事件接口、虚拟输入
    "INPUT_EVDEV",
    "INPUT_UINPUT",
    "HID",
    "USB_HID",
    "HIDRAW",
    # USB OTG（MUSB）：host 模式接手柄 / U 盘，device 模式给 ROCKNIX 的 USB gadget
    "USB",
    "USB_MUSB_HDRC",
    "USB_MUSB_MEDIATEK",
    "USB_CONFIGFS",
    "USB_CONFIGFS_MASS_STORAGE",
    # ROCKNIX 的 performance / powersave 档位按名字写 governor
    "CPU_FREQ",
    "CPU_FREQ_GOV_POWERSAVE",
    "CPU_FREQ_GOV_CONSERVATIVE",
    "CPU_FREQ_GOV_ONDEMAND",
    "CPU_FREQ_GOV_SCHEDUTIL",
    "CPU_FREQ_GOV_PERFORMANCE",
    "DEVFREQ_GOV_SIMPLE_ONDEMAND",
    "RFKILL",
]

# 设备驱动 / 协议栈：编出来即可（=y 或 =m）
MUST_EXIST = [
    # 显示 + GPU（mesa panfrost，Mali-T720）
    "DRM_PANFROST",
    "BACKLIGHT_PWM",
    "TOUCHSCREEN_GOODIX",
    # 按键
    "KEYBOARD_MTK_KPD_MT6735",
    "KEYBOARD_MTK_PMIC",
    "USB_CONN_GPIO",
    # 电源
    "BATTERY_MT6328",
    "CHARGER_NCP1854",
    "RTC_DRV_MT6397",
    "POWER_SUPPLY",
    # 音频
    "SND",
    "SND_SOC",
    "SND_SOC_MT6735_MT6328",
    # Wi-Fi / 蓝牙（MTK CONNSYS；wlan_gen2.ko 由 MTK_COMBO_WIFI 编出）
    "MTK_COMBO",
    "MTK_COMBO_WIFI",
    "MTK_COMBO_BT",
    "CFG80211",
    "MAC80211",
    "BT",
    "BT_RFCOMM",
    "BT_BNEP",
    "BT_HIDP",
    "BT_HCIBTUSB",
    "UHID",
    # 手柄
    "INPUT_JOYDEV",
    "INPUT_JOYSTICK",
    "JOYSTICK_XPAD",
    "INPUT_FF_MEMLESS",
    "HID_SONY",
    "HID_NINTENDO",
    "HID_STEAM",
    "USB_STORAGE",
    # 其它 ROCKNIX 用到的
    "ZRAM",
    "BINFMT_MISC",
    "TUN",
    "WIREGUARD",
    "ISO9660_FS",
    "UDF_FS",
]

# 必须没开
MUST_BE_N = [
    # 模块不压缩：ROCKNIX 的 kmod / busybox insmod 只保证认未压缩的 .ko
    "MODULE_COMPRESS",
    # 内核 cmdline 必须来自 DTB（zimage64 shim 写的 zimage64,cmdline-override），不能被 CONFIG_CMDLINE 顶掉
    "CMDLINE_FORCE",
]


def parse(path):
    cfg = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("CONFIG_") and "=" in line:
                name, value = line[7:].split("=", 1)
                cfg[name] = value
            elif line.startswith("# CONFIG_") and line.endswith(" is not set"):
                cfg[line[9:-len(" is not set")]] = "n"
    return cfg


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("config", help="编出来的内核 .config（kbuild/.config）")
    args = ap.parse_args()
    cfg = parse(args.config)

    bad = []
    for name in MUST_BE_Y:
        if cfg.get(name) != "y":
            bad.append("需要 =y   CONFIG_%s（现在是 %s）" % (name, cfg.get(name, "未设置")))
    for name in MUST_EXIST:
        if cfg.get(name) not in ("y", "m"):
            bad.append("需要 =y/m CONFIG_%s（现在是 %s）" % (name, cfg.get(name, "未设置")))
    for name in MUST_BE_N:
        if cfg.get(name, "n") != "n":
            bad.append("必须关闭  CONFIG_%s（现在是 %s）" % (name, cfg.get(name)))

    print("check_kernel_config: %d 项必须内置，%d 项必须存在，%d 项必须关闭" %
          (len(MUST_BE_Y), len(MUST_EXIST), len(MUST_BE_N)))
    if bad:
        print("check_kernel_config: 有 %d 项不满足：" % len(bad), file=sys.stderr)
        for line in bad:
            print("  " + line, file=sys.stderr)
        return 2
    print("check_kernel_config: 全部满足")
    return 0


if __name__ == "__main__":
    sys.exit(main())
