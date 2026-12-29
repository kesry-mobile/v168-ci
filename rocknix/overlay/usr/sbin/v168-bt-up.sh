#!/bin/sh
# V168 蓝牙拉起：本机蓝牙由 mtk_stp_bt_soc.ko 注册核内 hci0。
# 关键顺序：必须等 WMT 完成 do_common_drv_init（此时 STP 的转发回调才注册好），再首次加载 mtk_stp_bt_soc，
# 否则回调注册失败、收包指针 stp_if_rx 为空，芯片虽然回了数据也递不到 BlueZ，HCIDEVUP 报 ETIMEDOUT（2026-12-26 实机日志）。
exec >>/var/log/v168-bt.log 2>&1
echo "=== v168-bt-up $(date -u 2>/dev/null) ==="

i=0
while ! dmesg 2>/dev/null | grep -q 'do_common_drv_init:finish common driver init'; do
	i=$((i + 1))
	if [ "$i" -ge 45 ]; then
		echo "v168-bt: WMT do_common_drv_init not seen in dmesg after 45s, continuing anyway"
		break
	fi
	sleep 1
done
echo "v168-bt: WMT init ready check done after ${i}s"

for m in ecc ecdh_generic bluetooth mtk_stp_bt_soc; do
	if ! grep -q "^$m " /proc/modules; then
		if modprobe "$m" 2>&1; then
			echo "v168-bt: modprobe $m ok"
		else
			echo "v168-bt: modprobe $m failed"
		fi
	fi
done

i=0
while [ ! -d /sys/class/bluetooth/hci0 ] && [ "$i" -lt 15 ]; do
	i=$((i + 1))
	sleep 1
done
if [ ! -d /sys/class/bluetooth/hci0 ]; then
	echo "v168-bt: no hci0" >/dev/kmsg
	exit 0
fi

i=0
UP=0
while [ "$i" -lt 6 ]; do
	if timeout 20 /usr/sbin/v168-btup 0 up 2>&1; then
		UP=1
		break
	fi
	i=$((i + 1))
	sleep 2
done

if [ "$UP" = 1 ]; then
	echo "v168-bt: hci0 up ok" >/dev/kmsg
else
	echo "v168-bt: hci0 up failed after retries" >/dev/kmsg
fi

timeout 10 systemctl start bluetooth.service 2>/dev/null || true
sleep 2
timeout 5 bluetoothctl power on 2>/dev/null || true

# 自动重连已配对的手柄/设备（这样手柄连不上时不用打开界面菜单去连）
if [ "$UP" = 1 ]; then
	# 只跳过已在「设置 → 咪咕手柄」里手动绑定给中间层的具体 MAC（其余设备行为完全不变）
	bound_macs=""
	if [ -f /storage/.config/v168-migupad.json ]; then
		bound_macs=$(grep -oiE '"mac"[[:space:]]*:[[:space:]]*"[0-9a-f:]{17}"' /storage/.config/v168-migupad.json 2>/dev/null | grep -oiE '[0-9a-f]{2}(:[0-9a-f]{2}){5}' | tr 'a-z' 'A-Z')
	fi
	for round in 1 2 3 4; do
		all_ok=1
		for mac in $(timeout 5 bluetoothctl devices Paired 2>/dev/null | awk '{print $2}'); do
			if [ -n "$bound_macs" ] && echo "$bound_macs" | grep -qx "$mac"; then
				echo "v168-bt: skip $mac (bound to migupad middle layer)"
				continue
			fi
			if timeout 5 bluetoothctl info "$mac" 2>/dev/null | grep -q 'Connected: yes'; then
				continue
			fi
			all_ok=0
			echo "v168-bt: auto-connect $mac (round $round)"
			timeout 12 bluetoothctl connect "$mac" 2>&1 || true
		done
		[ "$all_ok" = 1 ] && break
		sleep 3
	done
fi
timeout 5 bluetoothctl show 2>&1 | head -n 20 || true
exit 0
