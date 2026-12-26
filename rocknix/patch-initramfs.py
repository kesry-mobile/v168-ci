#!/usr/bin/env python3
"""改 ROCKNIX 官方 initramfs 的 init，给 V168 加进度行和 USB 串口，并跳过两个会动屏幕的步骤。

第一次实机启动时，屏幕在 initramfs 挂上 linux 分区之后变黑，之后再没有任何输出，又没有可用的调试通道，
所以正常镜像的 initramfs 做这些改动：

* 定义 OSNAME=rocknix：官方 init 在 boot=FOLDER=… / disk=FOLDER=… 模式下要把分区里的 ${OSNAME}_flash、
  ${OSNAME}_storage 两个目录 bind 到 /flash、/storage，但 init 里没有给 OSNAME 赋值，于是去找不存在的
  /dev/bind_tmp/_flash，重试 15 次后关机 —— 这就是前两次实机启动「挂上分区后黑屏」的原因（进度行打出来了）。
* mount 失败时的报错写进内核日志（官方 init 把它丢掉了，屏幕上看不到原因）。
* 把 /flash 挂成只读的那一句从 `mount -o remount,ro /flash` 改成 `mount -o remount,bind,ro /flash`：
  官方写法（remount 不带 bind）改的是整个文件系统的只读标志，它假设 boot 和 disk 是两个分区；本机的 /flash 和
  /storage 在同一个分区上，照官方写法之后 /storage 再以读写方式挂载同一个分区会失败（或只读）。
  改成带 bind 之后只把 /flash 这一个挂载点设成只读。挂完 /storage 后会往内核日志打一行它是否可写。
* 进度行：init 每做完一个启动步骤（挂载 flash / 挂载 SYSTEM / 挂载 storage / …）就往 /dev/kmsg 打一行
  「v168-initramfs: <步骤> 完成」；每次 mount 调用、bind、卸载、重新挂载也各打一行（含返回值）。
  界面正常启动后这些行会被盖掉；卡在 initramfs 里时，屏幕上最后一行就是卡住的位置。
* 跳过 set_consolefont（换控制台字体）和 load_splash（清屏并画 ROCKNIX 图标）两步，让内核和 systemd 的输出
  一直留在屏幕上。
* 日志进 cache 分区：后台任务按 GPT 分区名找到 cache 分区，每 5 秒把挂载表和内核日志写进去 ——
  能按 ext4 挂上就写成文件 v168/boot.log（回到 Android 后从 /cache/v168/boot.log 取），挂不上就直接写分区开头。
* USB 串口：起一个 CDC ACM 的 USB 串口；主机连上后每 10 秒收到一次挂载表和内核日志末尾，并有一个 shell。
  init 自己的输出仍然打到屏幕。OTG 口切到设备模式靠内核里的 USB connector 驱动（USB_CONN_GPIO 现在是内置的；
  如果它被编成模块，这里会把模块放进去并在 init 开头加载）。

调试版 boot.img 用同一份改过的 initramfs，只是 cmdline 多了 console=ttyGS0（内核和 systemd 的输出也进 USB 串口）
和 systemd.debug_shell=ttyGS0（进入真正的系统后 USB 串口上有一个 root shell）。

用法：python3 rocknix/patch-initramfs.py <initramfs.cpio.gz> <out.cpio.gz> <lib/modules 目录>
"""

import gzip
import os
import stat
import sys

MARK_AFTER_STEP = '''  ${BOOT_STEP}
  echo "v168-initramfs: ${BOOT_STEP} done" >/dev/kmsg
  [ -n "${DEBUG}" ] && break_after ${BOOT_STEP}
'''

MARK_BEFORE_SWITCH = '''exec /usr/bin/busybox switch_root /sysroot /usr/lib/systemd/systemd ${INIT_ARGS} ${INIT_UNIT}
'''

# 必须插在 mount --move /dev（/sys 也在附近一起搬走）之前：搬完之后 /dev/kmsg 和 /sys/kernel/config 都不在了
MARK_BEFORE_MOVE = '''# ===== V168：在搬走 /dev、/sys 之前拆掉早期 USB 串口 gadget =====
echo "v168-initramfs: all steps done, switching to systemd" >/dev/kmsg
if [ -d /sys/kernel/config/usb_gadget/v168ser ]; then
  echo "" >/sys/kernel/config/usb_gadget/v168ser/UDC 2>/dev/null
  for cfg in /sys/kernel/config/usb_gadget/v168ser/configs/*; do
    [ -d "$cfg" ] || continue
    for l in "$cfg"/*; do
      [ -L "$l" ] && rm -f "$l"
    done
  done
  for d in /sys/kernel/config/usb_gadget/v168ser/configs/*/strings/* /sys/kernel/config/usb_gadget/v168ser/functions/* /sys/kernel/config/usb_gadget/v168ser/configs/* /sys/kernel/config/usb_gadget/v168ser/strings/*; do
    [ -d "$d" ] && rmdir "$d" 2>/dev/null
  done
  rmdir /sys/kernel/config/usb_gadget/v168ser 2>/dev/null
  echo "v168-initramfs: USB serial gadget removed, UDC free for the system" >/dev/kmsg
fi
/usr/bin/busybox mount --move /dev /sysroot/dev
'''

# 每一步里再细分：mount 调用、bind、umount、remount 都各打一行
MARK_MOUNT_COMMON = '''    mount ${MOUNT_OPTIONS} $1 $2 >/dev/null 2>/dev/kmsg
    RC=$?
    echo "v168-initramfs: mount -o $3 $1 -> $2 (rc=$RC)" >/dev/kmsg
    [ "$RC" -eq "0" ] && ERR_ENV=0 && break
'''
MARK_MOUNT_FOLDER = '''  mount_common "$target" "/dev/bind_tmp" "rw,noatime"
  echo "v168-initramfs: $target mounted on /dev/bind_tmp, binding ${OSNAME}_$(basename $2) to $2" >/dev/kmsg
  mount_common "/dev/bind_tmp/${OSNAME}_$(basename $2)" "$2" "bind"
  echo "v168-initramfs: bind to $2 done" >/dev/kmsg
  umount /dev/bind_tmp &>/dev/null
  echo "v168-initramfs: /dev/bind_tmp unmounted" >/dev/kmsg
  [ "$2" = "/flash" ] && mount -o remount,bind,ro /flash
  [ "$2" = "/flash" ] && echo "v168-initramfs: /flash remounted read-only (bind mount only)" >/dev/kmsg
  if [ "$2" = "/storage" ]; then
    if ( : >/storage/.v168-rwtest ) 2>/dev/null; then
      rm -f /storage/.v168-rwtest
      echo "v168-initramfs: /storage is writable" >/dev/kmsg
    else
      echo "v168-initramfs: /storage is NOT writable" >/dev/kmsg
    fi
  fi
'''
MARK_MOUNT_SYSROOT = '''    mount_part "/flash/${IMAGE_SYSTEM}" "/sysroot" "ro,loop"
  fi
  echo "v168-initramfs: SYSTEM mounted on /sysroot: $(ls /sysroot | tr "\\n" " ")" >/dev/kmsg
'''
# USB 串口（正常镜像里也放一个；主机不连也不影响启动）
# ROCKNIX 这份 init 用 boot=FOLDER=… / disk=FOLDER=… 时，要把分区里的 ${OSNAME}_flash / ${OSNAME}_storage
# 两个目录 bind 到 /flash、/storage，但 init 里从头到尾没有给 OSNAME 赋值（functions 里也没有），
# 于是它去找 /dev/bind_tmp/_flash —— 不存在 —— 重试 15 次 后关机。
# 第一次和第二次实机启动的「黑屏」就是这轮关机（进度行把原因打出来了）。这里把它定义成和 os-release 一致。
MARK_OSNAME = '''
# ===== V168：官方 init 里的 OSNAME 没有定义，FOLDER 模式会去找 /dev/bind_tmp/_flash =====
OSNAME=rocknix
'''
MARK_USB = '''
# ===== V168：USB 串口（CDC ACM），主机连上后每 10 秒收到一次状态，并有一个 shell =====
mount -t configfs none /sys/kernel/config 2>/dev/null
[ -f /usb-conn-gpio.ko ] && insmod /usb-conn-gpio.ko 2>/dev/null
G=/sys/kernel/config/usb_gadget/v168ser
if [ -d /sys/kernel/config/usb_gadget ] && [ ! -d "$G" ]; then
  mkdir -p "$G/strings/0x409" "$G/configs/c.1/strings/0x409" "$G/functions/acm.gs0"
  echo 0x1d6b > "$G/idVendor"
  echo 0x0104 > "$G/idProduct"
  echo "v168-rocknix" > "$G/strings/0x409/serialnumber"
  echo "v168" > "$G/strings/0x409/manufacturer"
  echo "V168 console" > "$G/strings/0x409/product"
  ln -sfn "$G/functions/acm.gs0" "$G/configs/c.1/acm.gs0"
  (
    # UDC 和角色切换可能晚到：后台反复尝试绑定
    i=0
    while [ $i -lt 60 ]; do
      UDC=$(ls /sys/class/udc 2>/dev/null | head -1)
      [ -n "$UDC" ] && echo "$UDC" > "$G/UDC" 2>/dev/null && break
      i=$((i + 1))
      sleep 2
    done
  ) &
  (
    while true; do
      [ -e /dev/ttyGS0 ] || { sleep 2; continue; }
      echo "v168-initramfs: USB serial (ttyGS0) available" >/dev/kmsg
      break
    done
    exec 4<>/dev/ttyGS0
    while true; do
      { echo "===== $(cut -d. -f1 /proc/uptime) s ====="; cat /proc/mounts; echo "--- dmesg tail ---"; dmesg | tail -n 12; } >&4 2>/dev/null
      sleep 10
    done
  ) &
  (
    while true; do
      [ -e /dev/ttyGS0 ] || { sleep 2; continue; }
      exec 3<>/dev/ttyGS0
      while true; do sh -i <&3 >&3 2>&3; sleep 1; done
    done
  ) &
fi
'''

MARK_CACHE = '''
# ===== V168：把启动日志写进 cache 分区，回到 Android 后从 /cache/v168/boot.log 取 =====
# cache 分区按 GPT 分区名查找（盘号可能是 mmcblk0 也可能是 mmcblk1）。能按 ext4 挂上就写文件；
# 挂不上就把文本直接写到分区开头的原始数据里（在 Android 里用 dd 读出来看）。
(
  CACHE_DEV=
  i=0
  while [ $i -lt 30 ]; do
    for u in /sys/block/mmcblk*/mmcblk*p*/uevent; do
      [ -f "$u" ] || continue
      if grep -q '^PARTNAME=cache$' "$u" 2>/dev/null; then
        devname=${u%/uevent}
        devname=${devname##*/}
        CACHE_DEV=/dev/$devname
        break
      fi
    done
    [ -n "$CACHE_DEV" ] && break
    i=$((i + 1))
    sleep 1
  done
  echo "v168-initramfs: cache partition = ${CACHE_DEV:-not found}" >/dev/kmsg
  [ -n "$CACHE_DEV" ] || exit 0
  mkdir -p /v168cache
  if mount -t ext4 -o rw,noatime "$CACHE_DEV" /v168cache 2>/dev/null; then
    echo "v168-initramfs: cache partition mounted as ext4, log goes to v168/boot.log on it" >/dev/kmsg
    RAW=0
  else
    echo "v168-initramfs: cache partition is not ext4-mountable, log written raw at its start" >/dev/kmsg
    RAW=1
  fi
  while true; do
    {
      echo "===== V168 boot log (uptime $(cut -d. -f1 /proc/uptime) s) ====="
      echo "--- mounts ---"
      cat /proc/mounts
      echo "--- dmesg ---"
      dmesg
    } >/v168log.new 2>&1
    mv /v168log.new /v168log
    if [ "$RAW" = 0 ]; then
      mkdir -p /v168cache/v168
      cp /v168log /v168cache/v168/boot.log 2>/dev/null
    else
      dd if=/v168log of="$CACHE_DEV" bs=4096 conv=notrunc,fsync 2>/dev/null
    fi
    sync
    sleep 5
  done
) &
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
    src, dst, moddir = sys.argv[1], sys.argv[2], sys.argv[3]
    entries = read_newc(gzip.decompress(open(src, "rb").read()))
    names = [e[0] for e in entries]
    assert "init" in names and "usr/bin/busybox" in names, "不像 ROCKNIX 的 initramfs"

    # USB_CONN_GPIO 内置时没有这个 .ko（内核启动时已经切到设备模式）；编成模块时放进去并在 init 开头加载
    ko = None
    for root, _, files in os.walk(moddir):
        if "usb-conn-gpio.ko" in files:
            ko = os.path.join(root, "usb-conn-gpio.ko")

    out = []
    for name, m, rmaj, rmin, content in entries:
        if name == "init":
            text = content.decode()
            # 每一步之后打一行；切换到 systemd 之前再打一行
            text = replace_once(text,
                                "  ${BOOT_STEP}\n  [ -n \"${DEBUG}\" ] && break_after ${BOOT_STEP}\n",
                                MARK_AFTER_STEP, "启动步骤循环")
            text = replace_once(text,
                                "exec /usr/bin/busybox switch_root /sysroot /usr/lib/systemd/systemd ${INIT_ARGS} ${INIT_UNIT}\n",
                                MARK_BEFORE_SWITCH, "switch_root 那一行")
            text = replace_once(text,
                                "/usr/bin/busybox mount --move /dev /sysroot/dev\n",
                                MARK_BEFORE_MOVE, "mount --move /dev 那一行")
            # 跳过会动屏幕的两步
            text = replace_once(text, "    set_consolefont \\\n", "", "步骤列表里的 set_consolefont")
            text = replace_once(text, "    load_splash \\\n", "", "步骤列表里的 load_splash")
            # 细分的进度行
            text = replace_once(
                text,
                "    mount ${MOUNT_OPTIONS} $1 $2 >&${SILENT_OUT} 2>&1\n"
                "    [ \"$?\" -eq \"0\" ] && ERR_ENV=0 && break\n",
                MARK_MOUNT_COMMON, "mount_common 里的 mount 调用")
            text = replace_once(
                text,
                "  mount_common \"$target\" \"/dev/bind_tmp\" \"rw,noatime\"\n"
                "  mount_common \"/dev/bind_tmp/${OSNAME}_$(basename $2)\" \"$2\" \"bind\"\n"
                "  umount /dev/bind_tmp &>/dev/null\n"
                "\n"
                "  [ \"$2\" = \"/flash\" ] && mount -o remount,ro /flash\n",
                MARK_MOUNT_FOLDER, "mount_folder 的挂载过程")
            text = replace_once(
                text,
                "    mount_part \"/flash/${IMAGE_SYSTEM}\" \"/sysroot\" \"ro,loop\"\n"
                "  fi\n"
                "\n",
                MARK_MOUNT_SYSROOT, "mount_sysroot 里的挂载")
            # USB 串口
            anchor = ". /device.init 2>/dev/null\n"
            text = replace_once(text, anchor, anchor + MARK_OSNAME + MARK_USB + MARK_CACHE, "`. /device.init`")
            content = text.encode()
        out.append((name, m, rmaj, rmin, content))
    if ko:
        out.append(("usb-conn-gpio.ko", stat.S_IFREG | 0o644, 0, 0, open(ko, "rb").read()))

    with open(dst, "wb") as f:
        f.write(gzip.compress(write_newc(out), compresslevel=9, mtime=0))
    back = read_newc(gzip.decompress(open(dst, "rb").read()))
    init = [e for e in back if e[0] == "init"][0][4].decode()
    assert init.count("v168-initramfs: ${BOOT_STEP} done") == 1 and "v168-initramfs: all steps done" in init
    assert "load_splash \\" not in init and "set_consolefont \\" not in init and "V168：USB 串口" in init
    assert "PARTNAME=cache" in init and "OSNAME=rocknix\n" in init and "USB serial gadget removed" in init
    i_move = init.index("mount --move /dev /sysroot/dev")
    i_rm = init.index("USB serial gadget removed")
    assert i_rm < i_move, "USB serial teardown must run before /dev and /sys are moved"
    assert (back[-1][0] == "usb-conn-gpio.ko") == bool(ko)
    print("patch-initramfs: %d 个条目 -> %s（%d 字节）；进度行 %d 处" % (
        len(out), dst, os.path.getsize(dst), init.count("v168-initramfs:")))


if __name__ == "__main__":
    main()
