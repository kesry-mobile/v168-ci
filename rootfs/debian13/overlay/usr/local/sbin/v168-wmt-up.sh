#!/bin/sh
# V168: WMT/WiFi/BT/GNSS 用户态启动（等价 initramfs 的 load_wmt_mods + setup_wmt）。
# 顺序很重要：
#   1) 先 WMT 核心模块（mtk_wmt_detect / mtk_stp_wmt_soc / mtk_wmt_wifi_soc / mtk_stp_bt_soc / gnss）
#   2) wmtctl loader：设 chipid + do_connectivity_driver_init（WMT/BT/WLAN char dev）
#   3) modprobe wlan_gen2：initWlan → glRegisterBus → platform_driver_register("mt-wifi")
#      → 匹配 DT 的 wifi@180f0000（compatible = "mediatek,wifi"）→ HifAhbPltmProbe
#      → mtk_wcn_wmt_wlan_reg() 把 wlan_probe_cb = HifAhbProbe 登记给 WMT
#   4) wmtctl launcher（常驻命令服务；先 SET_STP_MODE=BTIF+FM_COMM 再循环读命令）
#   5) **wmtctl wifi on**：写 '1' 到 /dev/wmtWifi → mtk_wcn_wmt_func_on(WIFI)
#      → wmt_func_wifi_on() → mtk_wcn_wlan_probe()（= HifAhbProbe）→ pfWlanProbe
#      → wlanProbe → 注册 netdev **wlan0**
#      ← 这一步原来没有！原机是 libhardware_legacy.so 的 wifi_change_driver_state()
#        写 /dev/wmtWifi；Linux 这边没人写 → wlan_gen2 的 probe 永远不被调用 → wlan0 不出现
#        （2026-12-21 实机 dmesg 里 wlan_gen2 加载了但没有任何 probe 迹象，就是缺这一步）。
# 固件在 /etc/firmware（内核 WMT 驱动和 wmtctl 默认都用这个目录）。
modprobe mtk_wmt_detect 2>/dev/null || true
modprobe mtk_stp_wmt_soc 2>/dev/null || true
modprobe mtk_wmt_wifi_soc 2>/dev/null || true
modprobe mtk_stp_bt_soc 2>/dev/null || true
modprobe gnss-mtk-connsys 2>/dev/null || true

if [ -x /sbin/wmtctl ]; then
	/sbin/wmtctl loader || echo "v168-wmt: wmtctl loader 返回非 0" >&2
	modprobe wlan_gen2 2>/dev/null || true   # built-in 时没有这个 .ko，忽略

	# launcher 常驻（前台循环）→ 放后台，等它把 STP 模式设好再开 WIFI
	/sbin/wmtctl launcher -p /etc/firmware &
	LPID=$!
	sleep 2

	# 打开 WLAN 功能（写 /dev/wmtWifi '1'）→ 触发 wlanProbe → wlan0
	i=0
	while [ $i -lt 10 ]; do
		if /sbin/wmtctl wifi on; then
			break
		fi
		i=$((i + 1))
		sleep 1
	done
	if [ $i -ge 10 ]; then
		echo "v168-wmt: wmtctl wifi on 连续 10 次失败" >&2
	fi
	# 给 udev/驱动一点时间，把结果打到 journal 方便排查
	sleep 1
	if [ -e /sys/class/net/wlan0 ]; then
		echo "v168-wmt: wlan0 已出现"
	else
		echo "v168-wmt: wlan0 还没出现（/sys/class/net: $(ls /sys/class/net 2>/dev/null | tr '\n' ' ')）" >&2
	fi

	wait $LPID
fi
modprobe wlan_gen2 2>/dev/null || true
echo "v168-wmt: /sbin/wmtctl 不在，跳过" >&2
