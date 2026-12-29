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

# 早期快照只写一次：内核日志的缓冲区不大，启动几十秒后开头的部分（GPU、DRM、USB 的探测信息）就会被刷掉
mkdir -p "$MNT/v168"
{
  echo "===== V168 early snapshot (uptime $(cut -d. -f1 /proc/uptime) s) ====="
  dmesg | grep -i -E 'panfrost|mali|gpu|drm|dsi|panel|musb|otg|udc|role|usb-conn|extcon' | head -n 80
  echo "--- mounts ---"
  cat /proc/mounts
} >"$MNT/v168/early.log" 2>&1

while true; do
  mkdir -p "$MNT/v168"
  {
    echo "===== V168 system log ($(date), uptime $(cut -d. -f1 /proc/uptime) s) ====="
    echo "--- failed units ---"
    systemctl --failed --no-legend --no-pager 2>&1
    echo "--- key services ---"
    for u in sway essway rocknix-autostart v168-usb-mode NetworkManager v168-wmt v168-wifi v168-bt v168-migupad bluetooth iwd; do
      printf '%s: %s\n' "$u" "$(systemctl is-active "$u.service" 2>&1)"
    done
    echo "--- graphics ---"
    echo "DRM devices: $(ls /dev/dri 2>&1 | tr '\n' ' ')"
    echo "panfrost: $(ls /sys/bus/platform/drivers/panfrost/ 2>&1 | tr '\n' ' ')"
    dmesg | grep -i -E 'panfrost|mali|gpu' | tail -n 8
    echo "sway renderer: $(grep -i -E 'renderer|egl|gles|pixman|failed|error' /var/log/sway.log 2>/dev/null | tail -n 12 | cut -c1-160 | tr '\n' '|')"
    echo "--- EGL probe (v168-eglprobe) ---"
    cat /run/v168-eglprobe.txt 2>&1 | head -n 120
    echo "--- EGL probe context (unit, sway env, outputs, socket dir) ---"
    cat /run/v168-eglprobe-context.txt 2>&1 | head -n 160
    echo "--- EGL shim / fix messages (journal + kernel log) ---"
    journalctl -b --no-pager 2>&1 | grep -i 'v168-egl' | tail -n 30 | cut -c1-220
    dmesg | grep -i 'v168-egl' | tail -n 30
    echo "--- EGL / mesa debug from EmulationStation (journal) ---"
    journalctl -b --no-pager _COMM=emulationstation 2>&1 | grep -i -E 'egl|mesa|dri|driver|gbm|panfrost|kmsro|swrast|error|fail' | tail -n 40 | cut -c1-200
    echo "--- USB ---"
    echo "udc: $(ls /sys/class/udc 2>&1 | tr '\n' ' ') state: $(cat /sys/class/udc/*/state 2>/dev/null | tr '\n' ' ')"
    echo "usb_role: $(cat /sys/class/usb_role/*/role 2>/dev/null | tr '\n' ' ')"
    echo "force_role: $(cat /sys/module/usb_conn_gpio/parameters/force_role 2>/dev/null) id_level: $(cat /sys/module/usb_conn_gpio/parameters/id_level 2>/dev/null) manual_otg: $(cat /run/v168-usb-otg 2>/dev/null)"
    echo "usb devices: $(ls /sys/bus/usb/devices 2>/dev/null | tr '\n' ' ')"
    echo "gadgets: $(ls /sys/kernel/config/usb_gadget 2>&1 | tr '\n' ' ')"
    dmesg | grep -i -E 'musb|otg|udc|role|usb-conn|gadget' | tail -n 8
    echo "--- sway log tail ---"
    tail -n 25 /var/log/sway.log 2>&1 | cut -c1-200
    echo "--- EmulationStation logs ---"
    echo "files: $(ls /var/log/ 2>&1 | tr '\n' ' ')"
    tail -n 40 /var/log/start_es.log 2>&1 | cut -c1-200
    tail -n 40 /var/log/es_log.txt 2>&1 | cut -c1-200
    echo "--- v168-usb-mode journal ---"
    journalctl -b --no-pager -u v168-usb-mode.service 2>&1 | tail -n 30 | cut -c1-200
    echo "--- v168 services ---"
    journalctl -b --no-pager -u v168-growfs.service 2>&1 | tail -n 20 | cut -c1-200
    echo "--- v168-migupad (咪咕中间层) ---"
    journalctl -b --no-pager -u v168-migupad.service 2>&1 | tail -n 60 | cut -c1-220
    cat /run/v168-migupad-status.json 2>&1 | head -c 800; echo
    echo "migupad online: $(cat /run/v168-migupad-online 2>/dev/null || echo N/A)"
    echo "--- journal (last 400 lines) ---"
    journalctl -b --no-pager -n 400 2>&1 | cut -c1-200
    echo "--- bluetooth / BT bring-up ---"
    echo "hci devices: $(ls /sys/class/bluetooth 2>&1 | tr '\n' ' ')"
    timeout 5 bluetoothctl show 2>&1 | head -n 20
    tail -n 30 /var/log/v168-bt.log 2>&1 | cut -c1-200
    echo "--- iwd status ---"
    systemctl status iwd.service --no-pager 2>&1 | tail -n 12 | cut -c1-200
    echo "--- dmesg tail ---"
    dmesg | tail -n 150
  } >"$MNT/v168/boot.log.new" 2>&1
  mv "$MNT/v168/boot.log.new" "$MNT/v168/boot.log"
  journalctl -b --no-pager 2>&1 >"$MNT/v168/journal.log"
  sync
  sleep 10
done
