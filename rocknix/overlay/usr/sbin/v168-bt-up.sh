#!/bin/sh
# V168 蓝牙拉起（思路与 Debian 线 v168-bt-up.sh 一致）：
# 本机蓝牙是 MTK STP BT（mtk_stp_bt_soc.ko 注册核内 hci0，并在 HCIDEVUP 时才给芯片上电）。
# 必须在 v168-wmt 起来、WMT 固件补丁握手之后加载/上电，不能在 sysinit 抢跑。
exec >>/var/log/v168-bt.log 2>&1
echo "=== v168-bt-up $(date -u 2>/dev/null) ==="

# v168-wmt.service 是 Type=simple，launcher 进程刚起来就是 active；给固件下载留一点时间
sleep 5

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
while [ ! -d /sys/class/bluetooth/hci0 ] && [ "$i" -lt 30 ]; do
	i=$((i + 1))
	sleep 1
done
if [ ! -d /sys/class/bluetooth/hci0 ]; then
	echo "v168-bt: no hci0 after 30s" >/dev/kmsg
	exit 0
fi
echo "v168-bt: hci0 present after ${i}s"

i=0
UP=0
while [ "$i" -lt 10 ]; do
	if /usr/sbin/v168-btup 0 up 2>&1; then
		UP=1
		break
	fi
	i=$((i + 1))
	sleep 3
done

if [ "$UP" = 1 ]; then
	echo "v168-bt: hci0 up ok" >/dev/kmsg
else
	echo "v168-bt: hci0 up failed after retries" >/dev/kmsg
fi

systemctl start bluetooth.service 2>/dev/null || systemctl start bluetoothd.service 2>/dev/null || true
sleep 2
bluetoothctl show 2>&1 | head -n 20 || true
exit 0
