#!/bin/sh
# V168：界面（EmulationStation）没在 5 分钟内稳定启动时，把诊断信息打到屏幕（内核控制台），
# 并保存到 /storage/v168/。sway 占着显示的时候内核控制台的内容看不到，所以先把它停掉。
# 第一次实机启动时 ROCKNIX 黑屏、又没有串口，这个脚本是给这种情况准备的自救通道。
LOG=/storage/v168
UP_SERVICE=essway.service

stable=0
i=0
while [ "$i" -lt 60 ]; do        # 60 × 5 秒 = 5 分钟（第一次开机要拷默认设置、生成 locale，比较慢）
  if systemctl is-active --quiet "$UP_SERVICE"; then
    stable=$((stable + 1))
  else
    stable=0
  fi
  [ "$stable" -ge 6 ] && exit 0   # 连续 30 秒在运行才算界面起来了
  sleep 5
  i=$((i + 1))
done

mkdir -p "$LOG"
TS=$(date +%Y%m%d-%H%M%S)

report() {
  echo "===== V168: UI did not start within 5 min (uptime $(cut -d. -f1 /proc/uptime) s) ====="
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
  echo "--- dmesg tail ---"
  dmesg | tail -n 12
  echo "--- journal errors (last 20) ---"
  journalctl -b -p err --no-pager -n 20 2>&1 | cut -c1-160
  echo "--- sway log tail ---"
  tail -n 10 /var/log/sway.log 2>&1
}

report >"$LOG/boot-status-$TS.txt" 2>&1
journalctl -b --no-pager >"$LOG/journal-$TS.log" 2>&1
dmesg >"$LOG/dmesg-$TS.txt" 2>&1

systemctl stop essway.service sway.service 2>&1
sleep 3
report >/dev/console 2>&1
report | while read -r line; do echo "$line" >/dev/kmsg; done
echo "Saved to $LOG/boot-status-$TS.txt. USB network is on: ssh root@169.254.170.2 (default password)" >/dev/console
