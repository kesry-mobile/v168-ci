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
  echo "===== V168：界面没有在 5 分钟内启动（开机后 $(cut -d. -f1 /proc/uptime) 秒）====="
  echo "--- 没起来的服务 ---"
  systemctl --failed --no-legend --no-pager 2>&1
  echo "--- 关键服务 ---"
  for u in sway essway rocknix-autostart NetworkManager v168-wmt v168-wifi; do
    printf '%s: %s\n' "$u" "$(systemctl is-active "$u.service" 2>&1)"
  done
  echo "--- 图形 ---"
  echo "DRM 设备: $(ls /dev/dri 2>&1 | tr '\n' ' ')"
  echo "panfrost: $(ls /sys/bus/platform/drivers/panfrost/ 2>&1 | tr '\n' ' ')"
  dmesg | grep -i -E 'panfrost|mali|gpu' | tail -n 8
  echo "--- 内核日志末尾 ---"
  dmesg | tail -n 12
  echo "--- 系统日志里的错误（最后 20 行）---"
  journalctl -b -p err --no-pager -n 20 2>&1 | cut -c1-160
  echo "--- sway 日志末尾 ---"
  tail -n 10 /var/log/sway.log 2>&1
}

report >"$LOG/boot-status-$TS.txt" 2>&1
journalctl -b --no-pager >"$LOG/journal-$TS.log" 2>&1
dmesg >"$LOG/dmesg-$TS.txt" 2>&1

systemctl stop essway.service sway.service 2>&1
sleep 3
report >/dev/console 2>&1
report | while read -r line; do echo "$line" >/dev/kmsg; done
echo "诊断信息已保存到 $LOG/boot-status-$TS.txt；USB 网络默认开启：ssh root@169.254.170.2（密码是 rocknix 的默认值 rocknix）" >/dev/console
