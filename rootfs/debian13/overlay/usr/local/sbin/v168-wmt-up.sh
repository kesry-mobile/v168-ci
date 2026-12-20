#!/bin/sh
# V168: WMT/WiFi/BT/GNSS 用户态启动（等价 initramfs 的 load_wmt_mods + setup_wmt）。
# 顺序很重要：先 WMT 核心模块 → wmtctl loader（设 chipid + 驱动初始化）→ 再 wlan_gen2
# （没做 loader 就加载 WLAN 驱动可能 probe 卡住）→ wmtctl launcher（常驻命令服务）。
# 固件在 /vendor/firmware（wmtctl 默认 -p /vendor/firmware）。
modprobe mtk_wmt_detect 2>/dev/null || true
modprobe mtk_stp_wmt_soc 2>/dev/null || true
modprobe mtk_wmt_wifi_soc 2>/dev/null || true
modprobe mtk_stp_bt_soc 2>/dev/null || true
modprobe gnss-mtk-connsys 2>/dev/null || true

if [ -x /sbin/wmtctl ]; then
	/sbin/wmtctl loader || echo "v168-wmt: wmtctl loader 返回非 0" >&2
	modprobe wlan_gen2 || echo "v168-wmt: modprobe wlan_gen2 失败（$?）" >&2
	exec /sbin/wmtctl launcher
fi
modprobe wlan_gen2 || true
echo "v168-wmt: /sbin/wmtctl 不在，跳过" >&2
