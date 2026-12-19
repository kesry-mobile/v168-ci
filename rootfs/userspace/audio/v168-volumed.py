#!/usr/bin/env python3
# v168-volumed - 把音量键接进真正的音量控制 (PMIC MT6328 音频增益)
#
# 依据厂商 BSP 逐字实现（mt_soc_codec_63xx.c）:
#   增益表 DAC_DL_PGA_Headset_GAIN[] / DAC_DL_PGA_Handset_GAIN[]  (:2484-2497)
#     index : 0    1    2    3    4    5    6    7    8    9   10 ... 18    19
#     gain  : +8dB +7   +6   +5   +4   +3   +2   +1   0dB  -1   -2 ... -10  -40
#     *** 有效索引只有 0..19；20..31 未定义（写进去会出啪声/静音）***
#   Headset_PGAL_Set (:2608-2613)  -> ZCD_CON2, index,      mask 0x001f   (左)
#   Headset_PGAR_Set (:2635-2649)  -> ZCD_CON2, index << 7, mask 0x0f80   (右)
#   Handset_PGA_Set  (:2571-2584)  -> ZCD_CON3, index,      mask 0x001f   (听筒)
#   数字衰减 SetSdmLevel(:853)     -> AFE_DL_SDM_CON1 = level, mask 0xffff
#   交叉验证 setHpGainZero(:847)   -> index 8 = 0 dB
#
# 写入通道 = v168_audio_probe 的 sysfs "run" (preg)；回读 = pwrap regmap debugfs
# 按键来源 = evdev (mtk-kpd-mt6735: KEY_VOLUMEUP=115 / KEY_VOLUMEDOWN=114)
#
# PORT: 增量 B 的 ASoC 驱动 (platform mt6735-afe + codec mt6328) 落地后，
#       本守护进程应改成操作 ALSA 混音器控件 (Headset_PGAL_GAIN / Handset_PGA_GAIN)。

import os
import struct
import sys
import glob
import select

RUN = "/sys/devices/platform/audio-probe/run"
RR = "/sys/kernel/debug/regmap/10001000.pwrap/registers"

ZCD_CON2 = 0x0804
ZCD_CON2_MASK = 0x0F9F      # = 0x001f (HPL) | 0x0f80 (HPR)
ZCD_CON3 = 0x0806
ZCD_CON3_MASK = 0x001F

MINIDX = 0                  # 0 = +8 dB（最大）
MAXIDX = 18                 # 18 = -10 dB（最小，安静但可闻）
                            # 注意：厂商表 index 19 = -40 dB 比 18 深 30 dB，一步跳过去
                            # 会听到"啪"的一声（听感即静音）。故音量范围只取 0..18，
                            # 全程 1 dB/档、无台阶；要做"静音"应另做单独动作。
STEPS = 15
LEVEL = 8
EV_KEY = 1
KEY_VOLUMEDOWN = 114
KEY_VOLUMEUP = 115
EVSZ = struct.calcsize("qqHHi")


def preg_read(addr):
    try:
        with open(RR) as f:
            for line in f:
                a, _, v = line.partition(":")
                if int(a, 16) == addr:
                    return int(v.strip(), 16)
    except Exception:
        pass
    return None


def preg_rmw(addr, mask, val):
    cur = preg_read(addr)
    if cur is None:
        cur = 0
    new = (cur & ~mask) | (val & mask)
    with open(RUN, "w") as f:
        f.write("preg %04x %x\n" % (addr, new))
    return cur, new


def gain_index(level):
    """level 15 = 最大 (0dB, index 8) ; level 0 = 最小 (-40dB, index 19)"""
    return MINIDX + int(round((STEPS - level) * (MAXIDX - MINIDX) / float(STEPS)))


def apply(level):
    i = gain_index(level)
    try:
        c2, v2 = preg_rmw(ZCD_CON2, ZCD_CON2_MASK, (i << 7) | i)
        c3, v3 = preg_rmw(ZCD_CON3, ZCD_CON3_MASK, i)
    except Exception as e:
        print("v168-volumed: write failed: %s" % e, file=sys.stderr)
        return
    print("v168-volumed: level %2d  pga index %2d  ZCD_CON2 0x%04x->0x%04x  ZCD_CON3 0x%04x->0x%04x"
          % (level, i, c2, v2, c3, v3), flush=True)


def open_devices():
    fds = {}
    for p in sorted(glob.glob("/dev/input/event*")):
        try:
            fds[os.open(p, os.O_RDONLY | os.O_NONBLOCK)] = p
        except OSError:
            pass
    return fds


def main():
    apply(LEVEL)
    level = LEVEL
    fds = open_devices()
    if not fds:
        print("v168-volumed: no /dev/input/event* found", file=sys.stderr)
        return 1
    print("v168-volumed: watching %s" % ", ".join(fds.values()), flush=True)
    while True:
        r, _, _ = select.select(list(fds.keys()), [], [], 5)
        if not r:
            for fd in fds:
                os.close(fd)
            fds = open_devices()
            continue
        for fd in r:
            try:
                data = os.read(fd, EVSZ * 64)
            except OSError:
                continue
            for off in range(0, len(data) - EVSZ + 1, EVSZ):
                _, _, etype, code, value = struct.unpack_from("qqHHi", data, off)
                if etype != EV_KEY or value != 1:
                    continue
                if code == KEY_VOLUMEUP and level < STEPS:
                    level += 1
                    apply(level)
                elif code == KEY_VOLUMEDOWN and level > 0:
                    level -= 1
                    apply(level)
    return 0


if __name__ == "__main__":
    sys.exit(main())
