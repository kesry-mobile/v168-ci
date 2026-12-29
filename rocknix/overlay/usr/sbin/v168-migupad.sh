#!/bin/sh
# V168 咪咕手柄中间层启动包装：等 hci0 / BlueZ 就绪后拉起 Python 守护（日志走 stdout 进 journald）。
i=0
while [ ! -d /sys/class/bluetooth/hci0 ] && [ "$i" -lt 60 ]; do
	i=$((i + 1))
	sleep 1
done

for m in bluetooth rfcomm; do
	if ! grep -q "^$m " /proc/modules; then
		modprobe "$m" 2>&1 || true
	fi
done

i=0
while [ "$i" -lt 20 ]; do
	if bluetoothctl show 2>/dev/null | grep -q 'Powered:'; then
		break
	fi
	i=$((i + 1))
	sleep 1
done
bluetoothctl power on >/dev/null 2>&1 || true

exec /usr/bin/python3 -u /usr/lib/v168-migupad/migupad.py
