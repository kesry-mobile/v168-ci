#!/bin/sh
# V168: WMT/WiFi/BT/GNSS 用户态启动（v168-wmt.service 调用）。顺序：
#   1) WMT 核心模块（mtk_wmt_detect / mtk_stp_wmt_soc / mtk_wmt_wifi_soc / mtk_stp_bt_soc / gnss）
#   2) wmtctl loader：设 chipid + do_connectivity_driver_init（WMT/BT/WLAN 字符设备）
#   3) modprobe wlan_gen2：登记 wifi@180f0000 的 platform 驱动，把 wlan_probe_cb 交给 WMT
#   4) wmtctl launcher：常驻命令服务
#   5) WLAN 上电由 v168-wifi.service 完成（wmtctl wifi on）。
# 固件在 /etc/firmware（内核 WMT 驱动和 wmtctl 默认都用这个目录）。
modprobe mtk_wmt_detect 2>/dev/null || true
modprobe mtk_stp_wmt_soc 2>/dev/null || true
modprobe mtk_wmt_wifi_soc 2>/dev/null || true
# 注意：mtk_stp_bt_soc 不在这里加载！它必须在 WMT/STP 回调注册（do_common_drv_init）之后加载，
# 否则会调空回调导致收包指针注册不上、hci0 上电超时。由 v168-bt.service 在 WMT 就绪后再加载。
modprobe gnss-mtk-connsys 2>/dev/null || true

WMTCTL=/usr/sbin/wmtctl
if [ -x "${WMTCTL}" ]; then
	"${WMTCTL}" loader || echo "v168-wmt: wmtctl loader 返回非 0" >&2
	modprobe wlan_gen2 2>/dev/null || true
	exec "${WMTCTL}" launcher -p /etc/firmware
fi
modprobe wlan_gen2 2>/dev/null || true
echo "v168-wmt: ${WMTCTL} 不在，跳过" >&2
