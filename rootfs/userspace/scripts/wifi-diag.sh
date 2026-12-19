#!/bin/sh
# V168/MT6735 WiFi bring-up with BTIF tracing + register snapshots.
# Run right after a FRESH boot (fastboot boot), nothing loaded yet.
set -u
M=/usr/lib/modules/$(uname -r)
FLAG=/sys/bus/platform/drivers/mtk_btif/flag

echo "=== kernel $(uname -r), uptime $(cut -d' ' -f1 /proc/uptime) ==="

echo "=== [1] BTIF debug level -> 4 (LOUD) ==="
echo "8 4" > $FLAG 2>&1
echo "  $(cat $FLAG)"

echo "=== [2] launcher (patch search responder) ==="
systemctl stop v168-wmt-launcher.service 2>/dev/null
pkill -f wmt-launcher 2>/dev/null
sleep 1
/usr/local/bin/wmt-launcher -v > /tmp/wl.out 2>&1 &
sleep 1
echo "  pid $(pidof wmt-launcher)"

echo "=== [3] insmod ==="
for m in libarc4 cfg80211 mac80211 mtk_stp_wmt_soc mtk_wmt_wifi_soc wlan_gen2 mtk_wmt_detect; do
	/usr/bin/busybox insmod $M/$m.ko 2>&1
	echo "  $m rc=$?"
done
sleep 1

echo "=== [4] registers BEFORE power-on ==="
for r in 0x10006280 0x1000660C 0x10006610 0x10212018 0x10000000 0x10000004 \
	 0x18070000 0x18070008 0x1100C000 0x1100C004 0x1100C008 0x1100C014 \
	 0x1100C04C 0x1100C064 0x11000080 0x11000084; do
	printf "  %s = " $r; busybox devmem $r 32 2>&1
done

echo "=== [5] power-on + WiFi func on ==="
dmesg -C 2>/dev/null || true
timeout 120 /usr/local/bin/wmt-up 2>&1
echo "  wmt-up rc=$?"
sleep 1

echo "=== [6] registers AFTER power-on ==="
for r in 0x10006280 0x1000660C 0x10006610 0x10212018 0x10000000 0x10000004 \
	 0x18070000 0x18070008 0x1100C000 0x1100C004 0x1100C008 0x1100C014 \
	 0x1100C04C 0x1100C064 0x11000080 0x11000084; do
	printf "  %s = " $r; busybox devmem $r 32 2>&1
done

echo "=== [7] BTIF trace ==="
dmesg | grep -iE "btif" | head -100

echo "=== [8] other dmesg ==="
dmesg | grep -viE "btif" | tail -40

echo "=== [9] launcher log ==="
tail -15 /var/log/v168-wmt-launcher.log 2>&1

echo "=== [10] net ==="
ls /sys/class/net/
