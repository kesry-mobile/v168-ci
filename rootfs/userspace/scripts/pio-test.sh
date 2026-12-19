#!/bin/sh
# V168/MT6735 bring-up with BTIF in PIO mode instead of DMA.
#
# The BTIF driver runs Tx/Rx through the APDMA by default (BTIF_TX_MODE/
# BTIF_RX_MODE = BTIF_MODE_DMA).  The WMT/STP traffic is small, and PIO is the
# code path the vendor uses on platforms where BTIF DMA is not wired up, so
# test it explicitly: the driver exposes the switch through its flag attribute
# (case 0xc = tx/rx dma mode off).
set -u
M=/usr/lib/modules/$(uname -r)
F=/sys/bus/platform/drivers/mtk_btif/flag

echo "=== kernel $(uname -r) uptime $(cut -d' ' -f1 /proc/uptime) ==="
echo "=== [1] BTIF: trace level 4, then PIO mode ==="
echo "8 4" >$F; echo "  $(cat $F)"
echo "0xc" >$F; sleep 1
echo "  after 0xc: $(cat $F)"

echo "=== [2] insmod ==="
for m in libarc4 cfg80211 mac80211 mtk_stp_wmt_soc mtk_wmt_wifi_soc wlan_gen2 mtk_wmt_detect; do
	/usr/bin/busybox insmod $M/$m.ko 2>&1
	echo "  $m rc=$?"
done
sleep 2
echo "  launcher pid: $(pidof wmt-launcher)"

echo "=== [3] PIO again (now that the driver is up), then power on ==="
echo "0xc" >$F; sleep 1
timeout 150 /usr/local/bin/wmt-up 2>&1 | tail -10

echo "=== [4] WMT/STP trace ==="
grep -viE "MTK-BTIF|btif" /var/log/v168-klog.txt |
	grep -E "WMT|STP|CONSYS|patch|chip|hwcode|WIFI" | tail -45

echo "=== [5] BTIF mode line ==="
grep -iE "Tx Mode|BTIF's Tx" /var/log/v168-klog.txt | tail -3

echo "=== [6] net ==="
ls /sys/class/net/
