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
timeout 5 bluetoothctl show 2>&1 | head -n 20 || true
exit 0
