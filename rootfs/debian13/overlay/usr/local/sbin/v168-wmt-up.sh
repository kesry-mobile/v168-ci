#!/bin/sh
# V168: WMT/WiFi/BT/GNSS 用户态启动（等价 initramfs 的 load_wmt_mods + setup_wmt）。
# 模块来自 /lib/modules/7.0.10+/，固件在 /vendor/firmware（wmtctl 默认 -p /vendor/firmware）。
modprobe mtk_wmt_detect 2>/dev/null || true
modprobe mtk_stp_wmt_soc 2>/dev/null || true
modprobe mtk_wmt_wifi_soc 2>/dev/null || true
modprobe mtk_stp_bt_soc 2>/dev/null || true
modprobe wlan_gen2 2>/dev/null || true
modprobe gnss-mtk-connsys 2>/dev/null || true

if [ -x /sbin/wmtctl ]; then
	exec /sbin/wmtctl all
fi
echo "v168-wmt: /sbin/wmtctl 不在，跳过" >&2
