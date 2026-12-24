#!/usr/bin/env python3
"""改 ROCKNIX 官方 initramfs 的 init，给 V168 加两种东西（正常镜像用 markers，调试版 boot.img 用 debug）。

markers（正常镜像每次都用）：init 每做完一个启动步骤（挂载 flash / 挂载 SYSTEM / 挂载 storage / …）就在屏幕上
打一行「v168-initramfs: <步骤> 完成」。界面正常启动后这些行会被盖掉；如果卡在 initramfs 里，屏幕上最后一行就是
卡住的位置。

debug（调试版 boot.img，配合同名调试版 boot.img 的 cmdline：console=ttyGS0、systemd.debug_shell=ttyGS0）：
  1. 放进本机内核的 usb-conn-gpio.ko 并在 init 开头加载 —— 没有它 OTG 口不会切到设备模式，USB 串口起不来；
  2. 在 init 里起一个 CDC ACM 的 USB 串口，主机连上后把内核日志和 init 的跟踪日志（set -x）发过去，并给一个 shell；
  3. 在 switch_root 之前把挂载表和内核日志末尾写进跟踪日志，并关掉上面两个后台进程，把串口让给 systemd 的调试 shell。
  调试版下屏幕不再显示 init 自己的输出（都进了跟踪日志），内核日志照旧。

用法：python3 rocknix/patch-initramfs.py markers <initramfs.cpio.gz> <out.cpio.gz>
      python3 rocknix/patch-initramfs.py debug   <initramfs.cpio.gz> <out.cpio.gz> <lib/modules 目录>
"""
import gzip
import os
import stat
import sys

MARK_AFTER_STEP = '''  ${BOOT_STEP}
  echo "v168-initramfs: ${BOOT_STEP} 完成" >/dev/console
  [ -n "${DEBUG}" ] && break_after ${BOOT_STEP}
'''

MARK_BEFORE_SWITCH = '''echo "v168-initramfs: 所有步骤完成，切换到 systemd" >/dev/console
exec /usr/bin/busybox switch_root /sysroot /usr/lib/systemd/systemd ${INIT_ARGS} ${INIT_UNIT}
'''

DEBUG_BLOCK = r'''
# ===== V168 调试通道（只有调试版 boot.img 才有这段）=====
# USB 串口（CDC ACM）：主机连上后能看到内核日志和 init 的跟踪日志，并得到一个 shell。
mount -t configfs none /sys/kernel/config 2>/dev/null
[ -f /usb-conn-gpio.ko ] && insmod /usb-conn-gpio.ko 2>/dev/null
G=/sys/kernel/config/usb_gadget/v168dbg
if [ -d /sys/kernel/config/usb_gadget ] && [ ! -d "$G" ]; then
  mkdir -p "$G/strings/0x409" "$G/configs/c.1/strings/0x409" "$G/functions/acm.gs0"
  echo 0x1d6b > "$G/idVendor"
  echo 0x0104 > "$G/idProduct"
  echo "v168-rocknix-debug" > "$G/strings/0x409/serialnumber"
  echo "v168" > "$G/strings/0x409/manufacturer"
  echo "V168 debug console" > "$G/strings/0x409/product"
  ln -sfn "$G/functions/acm.gs0" "$G/configs/c.1/acm.gs0"
  i=0
  while [ $i -lt 30 ]; do
    UDC=$(ls /sys/class/udc 2>/dev/null | head -1)
    [ -n "$UDC" ] && break
    i=$((i + 1))
    sleep 1
  done
  [ -n "$UDC" ] && echo "$UDC" > "$G/UDC"
fi
set -x
exec 2>/dev/v168-trace.log
(
  # 日志转发：打开 ttyGS0 会一直等到主机连上；连上后先把内核日志发过去，再持续转发跟踪日志
  set +x
  exec 3</dev/v168-trace.log
  exec 4<>/dev/ttyGS0
  { echo "===== V168 debug: kernel log ====="; dmesg; echo "===== V168 debug: init trace ====="; } >&4
  # fd 3 的读写位置在多次 cat 之间保留：每次 cat 只会读到上一次之后新写进日志的内容
  while true; do
    cat <&3 >&4 2>/dev/null
    sleep 1
  done
) &
V168_DBG_PIDS="$!"
(
  # 交互 shell
  set +x
  exec 5<>/dev/ttyGS0
  while true; do
    sh -i <&5 >&5 2>&5
    sleep 1
  done
) &
V168_DBG_PIDS="$V168_DBG_PIDS $!"
'''

DEBUG_BEFORE_SWITCH = r'''
# ===== V168 调试通道：切到真正的系统之前 =====
{ echo "===== V168 debug: before switch_root ====="; cat /proc/mounts; echo "----- dmesg (tail) -----"; dmesg | tail -n 150; } >>/dev/v168-trace.log 2>&1
sleep 2
kill $V168_DBG_PIDS 2>/dev/null
'''


def read_newc(data):
    """解析 newc 归档，返回 [(name, mode, rdevmajor, rdevminor, content)]。"""
    entries = []
    pos = 0
    while True:
        assert data[pos:pos + 6] == b"070701", "不是 newc 归档（偏移 %d）" % pos
        f = [int(data[pos + 6 + i * 8:pos + 14 + i * 8], 16) for i in range(13)]
        mode, filesize, namesize = f[1], f[6], f[11]
        name = data[pos + 110:pos + 110 + namesize - 1].decode()
        pos = (pos + 110 + namesize + 3) & ~3
        content = data[pos:pos + filesize]
        pos = (pos + filesize + 3) & ~3
        if name == "TRAILER!!!":
            break
        entries.append((name, mode, f[9], f[10], content))
    return entries


def write_newc(entries):
    out = bytearray()

    def pad4():
        while len(out) % 4:
            out.append(0)

    for ino, (name, mode, rmaj, rmin, content) in enumerate(entries, 1):
        nb = name.encode() + b"\0"
        fields = [ino, mode, 0, 0, 1, 0, len(content), 0, 0, rmaj, rmin, len(nb), 0]
        out += b"070701" + "".join("%08x" % x for x in fields).encode()
        out += nb
        pad4()
        out += content
        pad4()
    nb = b"TRAILER!!!\0"
    fields = [0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, len(nb), 0]
    out += b"070701" + "".join("%08x" % x for x in fields).encode() + nb
    pad4()
    return bytes(out)


def replace_once(text, old, new, what):
    assert text.count(old) == 1, "init 里找不到：%s（匹配到 %d 处）" % (what, text.count(old))
    return text.replace(old, new)


def main():
    mode, src, dst = sys.argv[1], sys.argv[2], sys.argv[3]
    assert mode in ("markers", "debug"), mode
    entries = read_newc(gzip.decompress(open(src, "rb").read()))
    assert "init" in [e[0] for e in entries] and "usr/bin/busybox" in [e[0] for e in entries], "不像 ROCKNIX 的 initramfs"

    extra = []
    if mode == "debug":
        moddir = sys.argv[4]
        ko = None
        for root, _, files in os.walk(moddir):
            if "usb-conn-gpio.ko" in files:
                ko = os.path.join(root, "usb-conn-gpio.ko")
        assert ko, "%s 里没有 usb-conn-gpio.ko" % moddir
        extra.append(("usb-conn-gpio.ko", stat.S_IFREG | 0o644, 0, 0, open(ko, "rb").read()))

    out = []
    for name, m, rmaj, rmin, content in entries:
        if name == "init":
            text = content.decode()
            # markers：每一步之后打一行；切换到 systemd 之前再打一行
            text = replace_once(text,
                                "  ${BOOT_STEP}\n  [ -n \"${DEBUG}\" ] && break_after ${BOOT_STEP}\n",
                                MARK_AFTER_STEP, "启动步骤循环")
            text = replace_once(
                text,
                "exec /usr/bin/busybox switch_root /sysroot /usr/lib/systemd/systemd ${INIT_ARGS} ${INIT_UNIT}\n",
                MARK_BEFORE_SWITCH, "switch_root 那一行")
            if mode == "debug":
                anchor = ". /device.init 2>/dev/null\n"
                text = replace_once(text, anchor, anchor + DEBUG_BLOCK, "`. /device.init`")
                anchor = "exec /usr/bin/busybox switch_root /sysroot /usr/lib/systemd/systemd ${INIT_ARGS} ${INIT_UNIT}\n"
                text = replace_once(text, anchor, DEBUG_BEFORE_SWITCH + anchor, "switch_root 那一行")
            content = text.encode()
        out.append((name, m, rmaj, rmin, content))
    out += extra

    with open(dst, "wb") as f:
        f.write(gzip.compress(write_newc(out), compresslevel=9, mtime=0))
    back = read_newc(gzip.decompress(open(dst, "rb").read()))
    init = [e for e in back if e[0] == "init"][0][4].decode()
    assert init.count("v168-initramfs: ${BOOT_STEP} 完成") == 1 and "v168-initramfs: 所有步骤完成" in init
    if mode == "debug":
        assert "V168 调试通道" in init and back[-1][0] == "usb-conn-gpio.ko"
    print("patch-initramfs(%s): %d 个条目 -> %s（%d 字节）" % (mode, len(out), dst, os.path.getsize(dst)))


if __name__ == "__main__":
    main()
