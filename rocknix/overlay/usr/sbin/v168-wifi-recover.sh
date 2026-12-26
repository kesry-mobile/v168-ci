#!/bin/sh
# 开机尝试用本机已经保存过的 Wi-Fi 配置自动联网（不内置任何密码，只用 /storage 里已有的连接）。
# 脚本内不调用 systemctl，所有 nmcli 都加 timeout。
for round in 1 2; do
	if ip -4 addr show wlan0 2>/dev/null | grep -q 'inet '; then
		echo "v168-wifi-recover: wlan0 already has IPv4" >/dev/kmsg
		exit 0
	fi
	for c in $(nmcli -t -f NAME,TYPE connection show 2>/dev/null | awk -F: '$2 ~ /wireless/ {print $1}'); do
		echo "v168-wifi-recover: trying saved connection $c" >/dev/kmsg
		timeout 20 nmcli connection up id "$c" ifname wlan0 >/dev/null 2>&1 || true
		if ip -4 addr show wlan0 2>/dev/null | grep -q 'inet '; then
			echo "v168-wifi-recover: connected via $c" >/dev/kmsg
			exit 0
		fi
	done
	sleep 3
done
exit 0
