#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""给 V168 原机 LK（android/lk.img）打最小二进制补丁：让 `fastboot boot` 也能引导 arm64。

背景（详见 docs/1-lk-boot-64bit.md 末节，反汇编确认）：
  - 原机 LK 自带 K64 路径：boot_linux_fdt(0x41E19960) 读全局标志 0x41E581B0
    （GOT 槽 0x41E4C42C），非 0 走 64 位（解压 Image.gz 到 kernel_addr、对齐检查、
    lk_jump64→SMC 0x82000200），为 0 走 32 位。
  - 该标志只在平台初始化时由 platform_parse_bootopt(0x41E197B0) 按 **boot 分区**
    cmdline（固定地址 0x45000000+0x40）的第三段（"64"/"32"）设置一次。
  - cmd_boot(0x41E1BAC0)（fastboot boot）只设 g_boot_hdr(0x41E58198)，
    **从不设这个标志** → `fastboot boot` 一个 arm64 boot.img 时仍走 32 位路径。

补丁（只改 2 处，不改文件头、不改大小）：
  1) 0x41E1BAD6（body 偏移 0x1BAD6）处原指令 `mov.w r0,#0x260`（malloc 参数）
     改成 `bl 0x41E3FBCE` → 跳到我们放在 rodata 零填充里的 Thumb 小桩；
  2) 桩（0x41E3FBCE，38 字节，落在 0x3FBCD..0x3FC0C 的 63 字节零填充区，无引用）：
        ldrb.w r0,[r6,#0x52]   ; r6 = fastboot 下载的 boot_img_hdr；cmdline 在 +0x40
        cmp    r0,#'6'         ; 第三段（cmdline[0x12..0x13]）== "64" ?
        bne    not64
        ldrb.w r0,[r6,#0x53]
        cmp    r0,#'4'
        bne    not64
        movs   r0,#1
        b      store
     not64:
        movs   r0,#0
     store:
        ldr    r3,=0x41E581B0  ; 64 位标志
        str    r0,[r3]
        movw   r0,#0x260       ; 还原被替换的指令
        bx     lr
  这样：cmdline 第三段是 "64" → 标志=1（arm64 路径，内核拷到 0x45000000 再解压）；
  否则标志=0（32 位路径，行为与原机一致，Magisk 的 32 位 boot.img 仍可 fastboot boot）。

注意：`fastboot flash boot` 走 boot 分区 cmdline（64N2），本来就不需要这个补丁；
这个补丁只为 `fastboot boot` 服务。刷错 LK 变砖可用 SP Flash Tool 深刷原机 lk.img 回滚。
"""

import hashlib
import struct
import sys

BASE = 0x41E00000
HEADER_SIZE = 512

# 原机 LK（android/lk.img）的 sha256，防止拿错镜像来打补丁
STOCK_SHA256 = "e88f786b936743a1b9c0704b102b061b561c396d339a15cc52793d5024727877"

HOOK_OFF = 0x1BAD6          # body 偏移；原指令 mov.w r0,#0x260（4 字节）
HOOK_ORIG = bytes.fromhex("4ff41870")
CAVE_OFF = 0x3FBCE          # body 偏移；rodata 零填充区（0x3FBCD..0x3FC0C 共 63 字节）
CAVE_SPAN = (0x3FBCD, 0x3FC0C)
FLAG_VAR = 0x41E581B0       # 64 位标志（BSS）
BOOT_HDR_CMDLINE_OFF = 0x40  # boot_img_hdr 里 cmdline 的偏移
BOOTOPT_THIRD_OFF = 0x12     # cmdline 里 bootopt 第三段的偏移（"64N2" 的 "64"）


def u16(h):
    return struct.pack("<H", h)


def make_stub():
    """生成 Thumb-2 桩字节（含字面量），返回 (bytes, 注释列表)。"""
    # 目标地址：A = BASE + CAVE_OFF
    A = BASE + CAVE_OFF
    code = bytearray()

    def emit(raw, note):
        code.extend(raw)
        notes.append(note)

    notes = []
    emit(bytes.fromhex("96f85200"), "ldrb.w r0,[r6,#0x52]  ; cmdline[0x12] (hdr+0x40+0x12)")
    emit(u16(0x2836), "cmp r0,#'6'")
    # bne -> not64（桩内偏移 20）
    emit(u16(0xD105), "bne not64")
    emit(bytes.fromhex("96f85300"), "ldrb.w r0,[r6,#0x53]  ; cmdline[0x13]")
    emit(u16(0x2834), "cmp r0,#'4'")
    emit(u16(0xD101), "bne not64")
    emit(u16(0x2001), "movs r0,#1")
    emit(u16(0xE000), "b store")
    emit(u16(0x2000), "not64: movs r0,#0")
    emit(u16(0x4B02), "store: ldr r3,[pc,#8]  ; = 0x41E581B0")
    emit(u16(0x6018), "str r0,[r3]")
    emit(bytes.fromhex("40f26020"), "movw r0,#0x260  ; 还原被替换的指令")
    emit(u16(0x4770), "bx lr")
    emit(u16(0xBF00), "nop (对齐)")
    emit(struct.pack("<I", FLAG_VAR), ".word 0x%08X  ; 64 位标志" % FLAG_VAR)
    return bytes(code), notes


def make_bl(src_addr, dst_addr):
    """Thumb-2 BL 编码。"""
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


def verify_with_capstone(img, report):
    """用 capstone 反汇编校验补丁点（CI 里会 pip install capstone；没有就跳过）。"""
    try:
        from capstone import Cs, CS_ARCH_ARM, CS_MODE_THUMB
    except Exception as exc:  # pragma: no cover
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

    dump(BASE + HOOK_OFF, 8, "hook")
    dump(BASE + CAVE_OFF, 38, "stub")
    # 断言 hook 是 bl 到桩
    hook = next(md.disasm(body[HOOK_OFF:HOOK_OFF + 4], BASE + HOOK_OFF))
    assert hook.mnemonic == "bl", "hook 不是 bl: %s" % hook.mnemonic
    assert hook.operands[0].imm == BASE + CAVE_OFF, \
        "bl 目标不对: %#x" % hook.operands[0].imm
    # 断言桩里的 ldr 字面量指向 0x41E581B0
    insns = list(md.disasm(body[CAVE_OFF:CAVE_OFF + 38], BASE + CAVE_OFF))
    ldr = [i for i in insns if i.mnemonic == "ldr"]
    assert ldr, "桩里没有 ldr"
    ldr = ldr[0]
    lit_addr = ((ldr.address + 4) & ~3) + ldr.operands[1].mem.disp
    lit = struct.unpack_from("<I", body, lit_addr - BASE)[0]
    assert lit == FLAG_VAR, "字面量不对: %#x (应 %#x)" % (lit, FLAG_VAR)
    report.append("capstone 校验通过：hook=bl %#x，桩字面量=%#x" % (BASE + CAVE_OFF, lit))


def main(argv):
    if len(argv) != 3:
        print("用法: %s <原机 lk.img> <输出 patched lk.img>" % argv[0])
        return 2
    src, dst = argv[1], argv[2]
    img = bytearray(open(src, "rb").read())
    report = []

    sha = hashlib.sha256(img).hexdigest()
    report.append("输入: %s  size=%d  sha256=%s" % (src, len(img), sha))
    if sha != STOCK_SHA256:
        report.append("!! 输入镜像 sha256 与原机 lk.img 不一致，拒绝打补丁")
        print("\n".join(report))
        return 1

    body = img[HEADER_SIZE:]
    # 校验 hook 处原字节
    if bytes(body[HOOK_OFF:HOOK_OFF + 4]) != HOOK_ORIG:
        report.append("!! hook 处原字节不是 %s: %s" % (HOOK_ORIG.hex(), bytes(body[HOOK_OFF:HOOK_OFF + 4]).hex()))
        print("\n".join(report))
        return 1
    # 校验 cave 是零填充
    lo, hi = CAVE_SPAN
    cave = bytes(body[lo:hi])
    if any(cave):
        report.append("!! 桩区 0x%x..0x%x 不是全零（%d 字节）" % (lo, hi, len(cave)))
        print("\n".join(report))
        return 1
    report.append("校验通过：hook 原字节 %s；桩区 0x%x..0x%x 全零（%d 字节）"
                  % (HOOK_ORIG.hex(), lo, hi, len(cave)))

    stub, notes = make_stub()
    if CAVE_OFF + len(stub) > hi:
        report.append("!! 桩超出零填充区: 需要 %d 字节，可用 %d" % (len(stub), hi - CAVE_OFF))
        print("\n".join(report))
        return 1
    bl = make_bl(BASE + HOOK_OFF, BASE + CAVE_OFF)
    report.append("桩大小 %d 字节，bl 编码 %s" % (len(stub), bl.hex()))

    # 打补丁（body 偏移 -> 文件偏移 +512）
    img[HEADER_SIZE + HOOK_OFF:HEADER_SIZE + HOOK_OFF + 4] = bl
    img[HEADER_SIZE + CAVE_OFF:HEADER_SIZE + CAVE_OFF + len(stub)] = stub

    # 复核
    body2 = img[HEADER_SIZE:]
    assert bytes(body2[HOOK_OFF:HOOK_OFF + 4]) == bl
    assert bytes(body2[CAVE_OFF:CAVE_OFF + len(stub)]) == stub
    verify_with_capstone(bytes(img), report)

    open(dst, "wb").write(bytes(img))
    out_sha = hashlib.sha256(img).hexdigest()
    report.append("输出: %s  size=%d  sha256=%s" % (dst, len(img), out_sha))
    print("\n".join(report))
    open(dst + ".sha256", "w").write("%s  %s\n" % (out_sha, dst.rsplit("/", 1)[-1]))
    open(dst + ".report.txt", "w").write("\n".join(report) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
