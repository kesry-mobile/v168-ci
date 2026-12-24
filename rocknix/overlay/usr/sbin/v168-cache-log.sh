#!/bin/sh
# V168：把本次启动的系统日志持续写进 cache 分区的 ext4 文件系统（/cache/v168/boot.log、journal.log）。
# initramfs 阶段在分区里写过同一个文件；这里接上，进入真正的系统之后的部分也留在里面。
# 回到 Android 后用 adb 取：adb pull /cache/v168/boot.log
DEV=/dev/disk/by-partlabel/cache
MNT=/run/v168cache

i=0
while [ ! -e "$DEV" ] && [ "$i" -lt 30 ]; do
  i=$((i + 1))
  sleep 1
done
if [ ! -e "$DEV" ]; then
  echo "v168: 没有找到 cache 分区（$DEV），日志不写 cache" >/dev/kmsg
  exit 0
fi

mkdir -p "$MNT"
if ! grep -qs " $MNT " /proc/mounts; then
  if ! mount -t ext4 -o rw,noatime "$DEV" "$MNT"; then
    echo "v168: cache 分区挂不上 ext4，日志不写 cache" >/dev/kmsg
    exit 0
  fi
fi
echo "v168: 系统日志写到 cache 分区的 v168/ 目录" >/dev/kmsg

while true; do
  mkdir -p "$MNT/v168"
  {
    echo "===== V168 system log ($(date), uptime $(cut -d. -f1 /proc/uptime) s) ====="
    echo "--- failed units ---"
    systemctl --failed --no-legend --no-pager 2>&1
    echo "--- key services ---"
    for u in sway essway rocknix-autostart NetworkManager v168-wmt v168-wifi; do
      printf '%s: %s\n' "$u" "$(systemctl is-active "$u.service" 2>&1)"
    done
    echo "--- graphics ---"
    echo "DRM devices: $(ls /dev/dri 2>&1 | tr '\n' ' ')"
    echo "panfrost: $(ls /sys/bus/platform/drivers/panfrost/ 2>&1 | tr '\n' ' ')"
    dmesg | grep -i -E 'panfrost|mali|gpu' | tail -n 8
    echo "--- journal (last 400 lines) ---"
    journalctl -b --no-pager -n 400 2>&1 | cut -c1-200
    echo "--- dmesg tail ---"
    dmesg | tail -n 150
  } >"$MNT/v168/boot.log.new" 2>&1
  mv "$MNT/v168/boot.log.new" "$MNT/v168/boot.log"
  journalctl -b --no-pager 2>&1 >"$MNT/v168/journal.log"
  sync
  sleep 10
done
