#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""给 V168 原机 LK（android/lk.img）打最小二进制补丁。

三种模式（`--mode`）：

  flag   （默认）让 `fastboot boot` 也能引导 arm64：
    原机 LK 的 cmd_boot 只设 g_boot_hdr，不设 64 位标志（0x41E581B0，唯一设置点是
    平台初始化解析 boot 分区 cmdline），所以 `fastboot boot` arm64 会走 32 位路径。
    补丁在 cmd_boot（0x41E1BAD6）插 bl 到 rodata 零填充里的 Thumb 桩，按下载
    boot.img 的 cmdline 第三段（cmdline+0x12，"64"/"32"）设置该标志。

  marker  屏幕颜色标记（无串口定位卡在哪一步），三个点按执行顺序：
      * 0x41E01DB6（platform init 里 bl 0x41e1663c 之前，该调用返回非 0 就 ASSERT 死循环）
        → 橙色（0xE0 重复），然后原样调用 0x41e1663c 并返回其结果
      * 0x41E01DCA（<ASSERT> platform/mt6735/platform.c 打印处 → 随后 b . 死循环）
        → 粉色（0xF8 重复）
      * 0x41E1A120（"lk finished --> jump to linux kernel" 打印处，即将跳转）
        → 蓝色（0x1F 重复）
    共用桩：0x41E3FBCE（同一块 63 字节 rodata 零填充区），先填 8 MiB framebuffer。

  reset   「挂住」探针（framebuffer 写不显示时用；原机 cmdline 里 androidboot.bootreason=
    wdt_by_pass_pwk 也印证复位源是 WDT）：在 `--offset` 指定的 4 字节 bl 处插桩，
    桩里把 WDT 关掉（WDT_MODE=0x22000014）后 b . 。效果不依赖时间：
      * 该点被走到 -> 设备**不再自动重启**（黑屏挂着，要手动重启）；
      * 没走到     -> WDT 仍在 -> 仍 ~20 s 自动复位。
    用它按执行顺序逐点确认 LK 走到哪（0x41E01DB6 → 0x41E19E74 → 0x41E1A120）。

两种模式都用同一块零填充区（0x3FBCD..0x3FC0C，63 字节），互斥。

回滚：刷原机 lk.img（artifacts/lk/lk-stock.img）；fastboot 不可用时 SP Flash Tool 深刷。
"""

import argparse
import hashlib
import struct
import sys

BASE = 0x41E00000
HEADER_SIZE = 512

STOCK_SHA256 = "e88f786b936743a1b9c0704b102b061b561c396d339a15cc52793d5024727877"

# 共用的 rodata 零填充区（63 字节：0x3FBCD..0x3FC0C），两种模式的桩都放这里
CAVE_OFF = 0x3FBCE
CAVE_SPAN = (0x3FBCD, 0x3FC0C)

# ---- flag 模式 ----
HOOK_OFF = 0x1BAD6          # body 偏移；原指令 mov.w r0,#0x260（4 字节）
HOOK_ORIG = bytes.fromhex("4ff41870")
FLAG_VAR = 0x41E581B0       # 64 位标志（BSS）

# ---- marker 模式（v2）----
# 三个点都在 platform init / boot 流程的公共路径上，按执行顺序：
M_INIT_OFF = 0x1DB6         # bl 0x41e1663c（platform init 的 ASSERT 检查前）
M_INIT_ORIG = bytes.fromhex("14f041fc")
M_ASSERT_OFF = 0x1DCA       # bl 0x41e1e744（<ASSERT> platform/mt6735/platform.c 打印，进死循环前）
M_ASSERT_ORIG = bytes.fromhex("1cf0bbfc")
M_JUMP_OFF = 0x1A120        # bl 0x41e1e744（"lk finished --> jump to linux kernel"，即将跳转）
M_JUMP_ORIG = bytes.fromhex("04f010fb")
M_INIT_COLOR = 0xE0         # 橙
M_ASSERT_COLOR = 0xF8       # 粉
M_JUMP_COLOR = 0x1F         # 蓝
FB_PA = 0x7F000000
FB_FILL = 0x00800000        # 8 MiB

# ---- reset 模式（时间信号）----
WDT_BASE = 0x10007000       # mt6735/mt6737 TOPRGU
WDT_MODE_OFF = 0x00
WDT_SWRST_OFF = 0x14
WDT_SWRST_KEY = 0x1209
WDT_MODE_DIS = 0x22000014   # KEY(0x22000000) | EXRST_EN | AUTO_START，EN=0
# 按执行顺序的几个探测点（都是 4 字节 bl）
RESET_POINTS = {
    0x1DB6: "platform-init ASSERT 检查前 (bl 0x41e1663c)",
    0x19E74: "进入 64 位路径 (bl 0x41e03eb4)",
    0x1A120: "即将跳转 (bl dprintf 'lk finished')",
}


def u16(h):
    return struct.pack("<H", h)


def make_bl(src_addr, dst_addr):
    off = dst_addr - (src_addr + 4)
    if not (-0x1000000 <= off < 0x1000000):
        raise ValueError("bl 目标超出范围: %#x" % off)
    s = (off >> 24) & 1
    i1 = (off >> 23) & 1
    i2 = (off >> 22) & 1
    j1 = (~(i1 ^ s)) & 1
    j2 = (~(i2 ^ s)) & 1
    imm10 = (off >> 12) & 0x3FF
    imm11 = (off >> 1) & 0x7FF
    h1 = 0xF000 | (s << 10) | imm10
    h2 = 0xD000 | (j1 << 13) | (j2 << 11) | imm11
    return struct.pack("<HH", h1, h2)


def make_flag_stub():
    """cmd_boot 里按下载 cmdline 第三段设 64 位标志的桩（38 字节）。"""
    A = BASE + CAVE_OFF
    code = bytearray()
    code += bytes.fromhex("96f85200")      # ldrb.w r0,[r6,#0x52]
    code += u16(0x2836)                    # cmp r0,#'6'
    code += u16(0xD105)                    # bne not64
    code += bytes.fromhex("96f85300")      # ldrb.w r0,[r6,#0x53]
    code += u16(0x2834)                    # cmp r0,#'4'
    code += u16(0xD101)                    # bne not64
    code += u16(0x2001)                    # movs r0,#1
    code += u16(0xE000)                    # b store
    code += u16(0x2000)                    # not64: movs r0,#0
    code += u16(0x4B02)                    # store: ldr r3,[pc,#8]
    code += u16(0x6018)                    # str r0,[r3]
    code += bytes.fromhex("40f26020")      # movw r0,#0x260
    code += u16(0x4770)                    # bx lr
    code += u16(0xBF00)                    # nop
    code += struct.pack("<I", FLAG_VAR)    # literal
    return bytes(code)


def make_marker_stub():
    """屏幕颜色标记桩（56 字节）：
       0x00 paint:  r0 = 颜色字节；填 8 MiB @0x7F000000（破坏 r1-r4，保留 r5+、lr）
       0x22 site_A: 橙色，然后调用 0x41e1663c 并返回其结果（替换 0x41E01DB6 的 bl）
       0x30 site_C: 粉色（替换 0x41E01DCA 的 bl dprintf —— ASSERT 死循环路径）
       0x34 site_B: 蓝色（替换 0x41E1A120 的 bl dprintf —— 即将跳转）
    """
    A = BASE + CAVE_OFF
    code = bytearray()
    code += struct.pack("<HH", 0xF8DF, 0x1018)          # off0  ldr.w r1,[pc,#24] -> FB_PA
    code += struct.pack("<HH", 0xF8DF, 0x2018)          # off4  ldr.w r2,[pc,#24] -> FB_FILL
    code += u16(0x0203)                                 # off8  lsls r3,r0,#8
    code += u16(0x4303)                                 # off10 orrs r3,r0
    code += u16(0x0400 | (16 << 6) | (3 << 3) | 4)      # off12 lsls r4,r3,#16
    code += u16(0x4323)                                 # off14 orrs r3,r4
    code += u16(0x600B)                                 # off16 str r3,[r1]
    code += u16(0x3104)                                 # off18 adds r1,#4
    code += u16(0x3A04)                                 # off20 subs r2,#4
    code += u16(0xD1FB)                                 # off22 bne off16
    code += u16(0x4770)                                 # off24 bx lr
    code += struct.pack("<I", FB_PA)                    # off26 literal
    code += struct.pack("<I", FB_FILL)                  # off30 literal
    code += u16(0xB500)                                 # off34 site_A: push {lr}
    code += u16(0x2000 | M_INIT_COLOR)                  # off36 movs r0,#color
    code += make_bl(A + 38, A)                          # off38 bl paint
    code += make_bl(A + 42, 0x41E1663C)                 # off42 bl 0x41e1663c
    code += u16(0xBD00)                                 # off46 pop {pc}
    code += u16(0x2000 | M_ASSERT_COLOR)                # off48 site_C: movs r0,#color
    code += u16(0xE7E5)                                 # off50 b paint
    code += u16(0x2000 | M_JUMP_COLOR)                  # off52 site_B: movs r0,#color
    code += u16(0xE7E3)                                 # off54 b paint
    return bytes(code)


def make_reset_stub():
    """「挂住」桩（18 字节）：关 WDT（WDT_MODE=0x22000014，EN=0）后 b . 。

    和早先的「SWRST 立即复位」版本相比，这个信号不依赖时间：
      * 走到插桩点 -> WDT 被关、死循环 -> 设备**不再自动重启**（一直黑屏挂着，要手动重启）；
      * 没走到     -> WDT 仍在 -> 仍 ~20 s 自动复位（`androidboot.bootreason=wdt_by_pass_pwk` 印证复位源就是 WDT）。
    """
    A = BASE + CAVE_OFF
    code = bytearray()
    code += struct.pack("<HH", 0xF8DF, 0x100C)          # off0  ldr.w r1,[pc,#0xC] -> WDT_BASE(off14)
    code += u16(0x2222)                                 # off4  movs r2,#0x22
    code += u16(0x0612)                                 # off6  lsls r2,r2,#24
    code += u16(0x3214)                                 # off8  adds r2,#0x14
    code += u16(0x600A)                                 # off10 str r2,[r1]  WDT_MODE=0x22000014
    code += u16(0xE7FE)                                 # off12 b .
    code += struct.pack("<I", WDT_BASE)                 # off14 literal
    return bytes(code)


def verify_with_capstone(img, report, mode, offset=None):
    try:
        from capstone import Cs, CS_ARCH_ARM, CS_MODE_THUMB
    except Exception as exc:
        report.append("capstone 不可用，跳过反汇编校验: %s" % exc)
        return
    md = Cs(CS_ARCH_ARM, CS_MODE_THUMB)
    md.detail = True
    body = img[HEADER_SIZE:]

    def dump(addr, n, title):
        report.append("--- %s @ %#x" % (title, addr))
        off = addr - BASE
        for ins in md.disasm(body[off:off + n], addr):
            report.append("  %#x  %-8s %s" % (ins.address, ins.mnemonic, ins.op_str))

    if mode == "flag":
        dump(BASE + HOOK_OFF, 8, "hook")
        dump(BASE + CAVE_OFF, 38, "stub")
        hook = next(md.disasm(body[HOOK_OFF:HOOK_OFF + 4], BASE + HOOK_OFF))
        assert hook.mnemonic == "bl" and hook.operands[0].imm == BASE + CAVE_OFF, \
            "hook 不是 bl 到桩: %s %s" % (hook.mnemonic, hook.op_str)
        insns = list(md.disasm(body[CAVE_OFF:CAVE_OFF + 38], BASE + CAVE_OFF))
        ldr = [i for i in insns if i.mnemonic == "ldr"]
        assert ldr, "桩里没有 ldr"
        lit_addr = ((ldr[0].address + 4) & ~3) + ldr[0].operands[1].mem.disp
        lit = struct.unpack_from("<I", body, lit_addr - BASE)[0]
        assert lit == FLAG_VAR, "字面量不对: %#x (应 %#x)" % (lit, FLAG_VAR)
        report.append("capstone 校验通过：hook=bl %#x，桩字面量=%#x" % (BASE + CAVE_OFF, lit))
    elif mode == "reset":
        dump(BASE + offset, 8, "hang-probe hook")
        dump(BASE + CAVE_OFF, 18, "stub")
        ins = next(md.disasm(body[offset:offset + 4], BASE + offset))
        assert ins.mnemonic == "bl" and ins.operands[0].imm == BASE + CAVE_OFF, \
            "%#x 不是 bl 到桩: %s %s" % (BASE + offset, ins.mnemonic, ins.op_str)
        lit = struct.unpack_from("<I", body, CAVE_OFF + 14)[0]
        assert lit == WDT_BASE, "字面量不对: %#x" % lit
        report.append("capstone 校验通过：%#x = bl %#x（关 WDT 后 b . 挂住），字面量=%#x"
                      % (BASE + offset, BASE + CAVE_OFF, lit))
    else:
        dump(BASE + M_INIT_OFF, 8, "platform-init check hook")
        dump(BASE + M_ASSERT_OFF, 8, "ASSERT path hook")
        dump(BASE + M_JUMP_OFF, 8, "about-to-jump hook")
        dump(BASE + CAVE_OFF, 56, "stub")
        for off, want in ((M_INIT_OFF, BASE + CAVE_OFF + 34),
                          (M_ASSERT_OFF, BASE + CAVE_OFF + 48),
                          (M_JUMP_OFF, BASE + CAVE_OFF + 52)):
            ins = next(md.disasm(body[off:off + 4], BASE + off))
            assert ins.mnemonic == "bl" and ins.operands[0].imm == want, \
                "%#x 不是 bl %#x: %s %s" % (BASE + off, want, ins.mnemonic, ins.op_str)
        lits = [struct.unpack_from("<I", body, CAVE_OFF + 26)[0],
                struct.unpack_from("<I", body, CAVE_OFF + 30)[0]]
        assert lits == [FB_PA, FB_FILL], "桩字面量不对: %s" % [hex(x) for x in lits]
        inner = next(md.disasm(body[CAVE_OFF + 42:CAVE_OFF + 46], BASE + CAVE_OFF + 42))
        assert inner.mnemonic == "bl" and inner.operands[0].imm == 0x41E1663C, \
            "site_A 里没调回 0x41e1663c: %s %s" % (inner.mnemonic, inner.op_str)
        report.append("capstone 校验通过：init=bl %#x(橙) assert=bl %#x(粉) jump=bl %#x(蓝)；"
                      "site_A 内 bl 0x41e1663c；桩字面量=%s"
                      % (BASE + CAVE_OFF + 34, BASE + CAVE_OFF + 48, BASE + CAVE_OFF + 52,
                         [hex(x) for x in lits]))


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("dst")
    ap.add_argument("--mode", choices=("flag", "marker", "reset"), default="flag")
    ap.add_argument("--offset", type=lambda x: int(x, 0), default=None,
                    help="reset 模式：要插桩的 body 偏移（如 0x1A120）")
    args = ap.parse_args(argv[1:])

    img = bytearray(open(args.src, "rb").read())
    report = []
    sha = hashlib.sha256(img).hexdigest()
    report.append("输入: %s  size=%d  sha256=%s" % (args.src, len(img), sha))
    if sha != STOCK_SHA256:
        report.append("!! 输入镜像 sha256 与原机 lk.img 不一致，拒绝打补丁")
        print("\n".join(report))
        return 1

    body = img[HEADER_SIZE:]
    lo, hi = CAVE_SPAN
    if any(body[lo:hi]):
        report.append("!! 桩区 0x%x..0x%x 不是全零" % (lo, hi))
        print("\n".join(report))
        return 1

    if args.mode == "flag":
        if bytes(body[HOOK_OFF:HOOK_OFF + 4]) != HOOK_ORIG:
            report.append("!! hook 原字节不符: %s" % bytes(body[HOOK_OFF:HOOK_OFF + 4]).hex())
            print("\n".join(report))
            return 1
        stub = make_flag_stub()
        img[HEADER_SIZE + HOOK_OFF:HEADER_SIZE + HOOK_OFF + 4] = make_bl(BASE + HOOK_OFF, BASE + CAVE_OFF)
        img[HEADER_SIZE + CAVE_OFF:HEADER_SIZE + CAVE_OFF + len(stub)] = stub
        report.append("mode=flag 桩 %d 字节；hook=0x%x -> bl 0x%x" % (len(stub), HOOK_OFF, BASE + CAVE_OFF))
    elif args.mode == "reset":
        if args.offset is None:
            report.append("!! reset 模式需要 --offset")
            print("\n".join(report))
            return 1
        off = args.offset
        hw0 = struct.unpack_from("<H", body, off)[0]
        if (hw0 >> 11) not in (0x1D, 0x1E, 0x1F):
            report.append("!! %#x 不是 Thumb-2 32 位指令（hw0=%#06x），不能整条替换" % (off, hw0))
            print("\n".join(report))
            return 1
        orig = bytes(body[off:off + 4]).hex()
        stub = make_reset_stub()
        img[HEADER_SIZE + off:HEADER_SIZE + off + 4] = make_bl(BASE + off, BASE + CAVE_OFF)
        img[HEADER_SIZE + CAVE_OFF:HEADER_SIZE + CAVE_OFF + len(stub)] = stub
        report.append("mode=reset 桩 %d 字节；插桩 %#x（原字节 %s）→ 走到即关 WDT 挂住（不再自动重启）"
                      % (len(stub), off, orig))
    else:
        for off, want, name in ((M_INIT_OFF, M_INIT_ORIG, "init"),
                                (M_ASSERT_OFF, M_ASSERT_ORIG, "assert"),
                                (M_JUMP_OFF, M_JUMP_ORIG, "jump")):
            if bytes(body[off:off + 4]) != want:
                report.append("!! %s 点原字节不符: %s (期望 %s)"
                              % (name, bytes(body[off:off + 4]).hex(), want.hex()))
                print("\n".join(report))
                return 1
        stub = make_marker_stub()
        for off, tgt in ((M_INIT_OFF, CAVE_OFF + 34), (M_ASSERT_OFF, CAVE_OFF + 48),
                         (M_JUMP_OFF, CAVE_OFF + 52)):
            img[HEADER_SIZE + off:HEADER_SIZE + off + 4] = make_bl(BASE + off, BASE + tgt)
        img[HEADER_SIZE + CAVE_OFF:HEADER_SIZE + CAVE_OFF + len(stub)] = stub
        report.append("mode=marker(v2) 桩 %d 字节；init(0x%x,橙0x%02x) assert(0x%x,粉0x%02x) "
                      "jump(0x%x,蓝0x%02x)"
                      % (len(stub), M_INIT_OFF, M_INIT_COLOR, M_ASSERT_OFF,
                         M_ASSERT_COLOR, M_JUMP_OFF, M_JUMP_COLOR))

    if CAVE_OFF + len(stub) > hi:
        report.append("!! 桩超出零填充区")
        print("\n".join(report))
        return 1

    verify_with_capstone(bytes(img), report, args.mode, args.offset)
    open(args.dst, "wb").write(bytes(img))
    out_sha = hashlib.sha256(img).hexdigest()
    report.append("输出: %s  size=%d  sha256=%s" % (args.dst, len(img), out_sha))
    print("\n".join(report))
    open(args.dst + ".sha256", "w").write("%s  %s\n" % (out_sha, args.dst.rsplit("/", 1)[-1]))
    open(args.dst + ".report.txt", "w").write("\n".join(report) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
