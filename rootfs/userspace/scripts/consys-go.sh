#!/bin/sh
# Fresh-boot CONNSYS/WiFi bring-up on the vendor connectivity stack.
# Run over SSH right after a k38 boot; nothing must be loaded yet.
set -u
M=/usr/lib/modules/$(uname -r)
echo "=== kernel: $(uname -r), uptime: $(uptime | tr -s ' ') ==="
echo "=== pre-state ==="
echo "  loaded: $(cat /proc/modules | awk '{print $1}' | tr '\n' ' ')"
echo "  nodes:  $(ls /dev/stpwmt /dev/wmtWifi /dev/wmtdetect 2>&1 | tr '\n' ' ')"

echo "=== insmod ==="
for m in libarc4 cfg80211 mac80211 mtk_stp_wmt_soc mtk_wmt_wifi_soc wlan_gen2 mtk_wmt_detect; do
	/usr/bin/busybox insmod $M/$m.ko 2>&1
	echo "  $m rc=$?"
done
sleep 1

echo "=== wmt-up (detect init -> STP=BTIF -> WiFi func on) ==="
dmesg -C 2>/dev/null || true
timeout 150 /usr/local/bin/wmt-up 2>&1
echo "wmt-up rc=$?"

echo "=== net devices ==="
ls /sys/class/net/
echo "=== dmesg ==="
dmesg | tail -55
echo "=== firmware ==="
ls -l /etc/firmware/ 2>&1 | head -12
