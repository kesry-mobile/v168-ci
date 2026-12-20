#!/bin/sh
# V168: WMT/WiFi/BT/GNSS 用户态启动（等价 initramfs 的 load_wmt_mods + setup_wmt）。
# 顺序很重要：
#   1) 先 WMT 核心模块（mtk_wmt_detect / mtk_stp_wmt_soc / mtk_wmt_wifi_soc / mtk_stp_bt_soc / gnss）
#   2) wmtctl loader：设 chipid + do_connectivity_driver_init（WMT/BT/WLAN char dev）
#   3) modprobe wlan_gen2：initWlan → glRegisterBus → platform_driver_register("mt-wifi")
#      → 匹配 DT 的 wifi@180f0000（compatible = "mediatek,wifi"）→ HifAhbPltmProbe
#      → mtk_wcn_wmt_wlan_reg() 把 wlan_probe_cb = HifAhbProbe 登记给 WMT
#   4) wmtctl launcher：常驻命令服务（先 SET_PATCH_NAME / SET_STP_MODE=BTIF+FM_COMM 再循环读命令）
#   5) **WLAN 上电是另一个服务 v168-wifi.service**（wmtctl wifi on，写 /dev/wmtWifi '1'
#      → mtk_wcn_wmt_func_on(WIFI) → wmt_func_wifi_on() → mtk_wcn_wlan_probe() → wlanProbe → wlan0）。
#      ← 这一步 2026-12-21 之前一直没人做（wmtctl 里早就有 wifi 子命令，但没有服务调它）→ wlan0 不出现。
# 固件在 /etc/firmware（内核 WMT 驱动和 wmtctl 默认都用这个目录）。
modprobe mtk_wmt_detect 2>/dev/null || true
modprobe mtk_stp_wmt_soc 2>/dev/null || true
modprobe mtk_wmt_wifi_soc 2>/dev/null || true
modprobe mtk_stp_bt_soc 2>/dev/null || true
modprobe gnss-mtk-connsys 2>/dev/null || true

if [ -x /sbin/wmtctl ]; then
	/sbin/wmtctl loader || echo "v168-wmt: wmtctl loader 返回非 0" >&2
	modprobe wlan_gen2 2>/dev/null || true   # built-in 时没有这个 .ko，忽略
	exec /sbin/wmtctl launcher -p /etc/firmware
fi
modprobe wlan_gen2 2>/dev/null || true
echo "v168-wmt: /sbin/wmtctl 不在，跳过" >&2
