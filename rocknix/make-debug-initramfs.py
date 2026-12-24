#!/usr/bin/env python3
"""给 ROCKNIX 的 initramfs 加上调试通道，生成调试版 initramfs（配合同名的调试版 boot.img）。

调试版 boot.img 的 cmdline 里另有 console=ttyGS0（内核和 systemd 的输出也进 USB 串口）和
systemd.debug_shell=ttyGS0（进入真正的系统后 USB 串口上有一个 root shell）。

这里对官方 initramfs 做三件事：
  1. 放进本机内核的 usb-conn-gpio.ko，并在 init 开头加载它 —— 没有它 OTG 口不会切到设备模式，USB 串口起不来；
  2. 在 init 里起一个 CDC ACM 的 USB 串口（gadget），主机连上后把内核日志和 init 的跟踪日志（set -x）发过去，
     并给一个 initramfs 里的 shell；
  3. 在 switch_root 之前把挂载表和内核日志末尾写进跟踪日志，并关掉上面两个后台进程，把串口让给 systemd 的调试 shell。

屏幕上不再显示 init 自己的输出（都进了跟踪日志），内核日志照旧显示。

用法：python3 rocknix/make-debug-initramfs.py <initramfs.cpio.gz> <lib/modules 目录> <out.cpio.gz>
"""
import gzip
import os
import stat
import sys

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
  # 日志转发：等主机打开串口后（打开 ttyGS0 会一直等到主机连上）先把内核日志发过去，再持续转发跟踪日志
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

BEFORE_SWITCH = r'''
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


def main():
    src, moddir, dst = sys.argv[1:4]
    entries = read_newc(gzip.decompress(open(src, "rb").read()))
    names = [e[0] for e in entries]
    assert "init" in names and "usr/bin/busybox" in names, "不像 ROCKNIX 的 initramfs"

    ko = None
    for root, _, files in os.walk(moddir):
        if "usb-conn-gpio.ko" in files:
            ko = os.path.join(root, "usb-conn-gpio.ko")
    assert ko, "%s 里没有 usb-conn-gpio.ko" % moddir

    out = []
    for name, mode, rmaj, rmin, content in entries:
        if name == "init":
            text = content.decode()
            anchor = ". /device.init 2>/dev/null\n"
            assert text.count(anchor) == 1, "init 里找不到 `. /device.init` 这一行"
            text = text.replace(anchor, anchor + DEBUG_BLOCK)
            anchor = "exec /usr/bin/busybox switch_root /sysroot /usr/lib/systemd/systemd ${INIT_ARGS} ${INIT_UNIT}\n"
            assert text.count(anchor) == 1, "init 里找不到 switch_root 那一行"
            text = text.replace(anchor, BEFORE_SWITCH + anchor)
            content = text.encode()
        out.append((name, mode, rmaj, rmin, content))
    out.append(("usb-conn-gpio.ko", stat.S_IFREG | 0o644, 0, 0, open(ko, "rb").read()))

    with open(dst, "wb") as f:
        f.write(gzip.compress(write_newc(out), compresslevel=9, mtime=0))
    print("make-debug-initramfs: %d 个条目 -> %s（%d 字节）" % (len(out), dst, os.path.getsize(dst)))
    # 回读核对
    back = read_newc(gzip.decompress(open(dst, "rb").read()))
    init = [e for e in back if e[0] == "init"][0][4].decode()
    assert "V168 调试通道" in init and back[-1][0] == "usb-conn-gpio.ko"
    print("make-debug-initramfs: 回读核对通过（init 带调试通道，usb-conn-gpio.ko 在最后）")


if __name__ == "__main__":
    main()
