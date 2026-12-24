#!/bin/sh
# V168: WLAN 上电服务（v168-wifi.service 调用）。
# 写 '1' 到 /dev/wmtWifi → mtk_wcn_wmt_func_on(WMTDRV_TYPE_WIFI) → wmt_func_wifi_on()
#   → wlanProbe → 注册 netdev wlan0。
set -u
WMTCTL=/usr/sbin/wmtctl
if [ ! -x "${WMTCTL}" ]; then
	echo "v168-wifi: ${WMTCTL} 不在，跳过" >&2
	exit 0
fi

# 等 /dev/wmtWifi 出现（mtk_wmt_wifi_soc 模块起来后才有）+ launcher 把 STP 模式设好
i=0
while [ $i -lt 30 ]; do
	[ -e /dev/wmtWifi ] && break
	i=$((i + 1))
	sleep 1
done
if [ ! -e /dev/wmtWifi ]; then
	echo "v168-wifi: /dev/wmtWifi 30 s 内没出现（mtk_wmt_wifi_soc / wmtctl loader 有问题？）" >&2
	exit 1
fi
sleep 2

# 下发 WLAN 上电（最多 10 次，每次隔 1 s；已上电时返回 0）
i=0
while [ $i -lt 10 ]; do
	if "${WMTCTL}" wifi on; then
		break
	fi
	i=$((i + 1))
	sleep 1
done
if [ $i -ge 10 ]; then
	echo "v168-wifi: wmtctl wifi on 连续 10 次失败" >&2
	exit 1
fi

# 等 netdev 出现（最多 15 s）。接口名两种都认：wlan0（现在的内核），mt6625_0（旧内核的默认名）。
i=0
while [ $i -lt 15 ]; do
	if [ -e /sys/class/net/wlan0 ] || [ -e /sys/class/net/mt6625_0 ]; then
		break
	fi
	i=$((i + 1))
	sleep 1
done
if [ ! -e /sys/class/net/wlan0 ] && [ -e /sys/class/net/mt6625_0 ]; then
	echo "v168-wifi: 接口叫 mt6625_0，改名成 wlan0"
	ip link set dev mt6625_0 down 2>/dev/null || true
	ip link set dev mt6625_0 name wlan0 2>/dev/null || true
	ip link set dev wlan0 up 2>/dev/null || true
fi
if [ -e /sys/class/net/wlan0 ]; then
	echo "v168-wifi: wlan0 已出现"
	exit 0
fi
echo "v168-wifi: wlan0 还没出现（/sys/class/net: $(ls /sys/class/net 2>/dev/null | tr '\n' ' ')）" >&2
exit 1
