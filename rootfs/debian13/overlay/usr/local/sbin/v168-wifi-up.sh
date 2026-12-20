#!/bin/sh
# V168: WLAN 上电服务（v168-wifi.service 调用）。
# 写 '1' 到 /dev/wmtWifi → mtk_wcn_wmt_func_on(WMTDRV_TYPE_WIFI) → wmt_func_wifi_on()
#   → mtk_wcn_wlan_probe()（= wlan_gen2 在 HifAhbPltmProbe 里用 mtk_wcn_wmt_wlan_reg() 登记的
#      HifAhbProbe）→ pfWlanProbe → wlanProbe → 注册 netdev wlan0。
# 原机这一步是 libhardware_legacy.so 的 wifi_change_driver_state() 做的；
# 2026-12-21 之前 rootfs 里没有任何东西调 `wmtctl wifi on` → wlan_gen2 加载了但 probe 永不触发
# → dmesg 里没有 wlan0（wlan_gen2 的日志是 pr_debug，也看不到）。
# 依赖 v168-wmt.service（After=）：它把 wlan_gen2 加载好、launcher 起好。
set -u
if [ ! -x /sbin/wmtctl ]; then
	echo "v168-wifi: /sbin/wmtctl 不在，跳过" >&2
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

# 下发 WLAN 上电（最多 10 次，每次隔 1 s）
i=0
while [ $i -lt 10 ]; do
	if /sbin/wmtctl wifi on; then
		break
	fi
	i=$((i + 1))
	sleep 1
done
if [ $i -ge 10 ]; then
	echo "v168-wifi: wmtctl wifi on 连续 10 次失败" >&2
	exit 1
fi

# 等 wlan0 出现（wlanProbe 里 register_netdev，最多 15 s）
i=0
while [ $i -lt 15 ]; do
	[ -e /sys/class/net/wlan0 ] && break
	i=$((i + 1))
	sleep 1
done
if [ -e /sys/class/net/wlan0 ]; then
	echo "v168-wifi: wlan0 已出现"
	exit 0
fi
echo "v168-wifi: wlan0 还没出现（/sys/class/net: $(ls /sys/class/net 2>/dev/null | tr '\n' ' ')）" >&2
exit 1
