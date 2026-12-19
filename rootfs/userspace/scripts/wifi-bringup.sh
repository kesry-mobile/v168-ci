#!/bin/sh
# One-shot CONNSYS/WiFi bring-up on a freshly booted v168 Linux.
#
# Order matters (mirrors the vendor flow):
#   wmt core (mtk_stp_wmt_soc) -> wifi chardev (mtk_wmt_wifi_soc)
#   -> wlan driver (wlan_gen2) -> detect module -> /dev/wmtdetect ioctl
#   -> SOC driver init (registers the mtk_wmt platform driver, resolves the
#      EMI shared memory, attaches the CONN power domain)
#   -> write "1" to /dev/wmtWifi  => mtk_wcn_wmt_func_on(WIFI)
#      => CONNSYS power-on, firmware download, wlan0
set -u
M=/usr/lib/modules/$(uname -r)
echo "=== kernel ==="; uname -r; uptime

if [ ! -f $M/wlan_gen2.ko ]; then
	echo "no modules in $M"; exit 1
fi

echo "=== insmod ==="
for m in libarc4 cfg80211 mac80211 mtk_stp_wmt_soc mtk_wmt_wifi_soc wlan_gen2 mtk_wmt_detect; do
	/usr/bin/busybox insmod $M/$m.ko 2>&1
	echo "  $m rc=$?"
done
cat /proc/modules | awk '{print "  loaded:", $1}'

echo "=== trigger SOC driver init (chipid 0x0321) ==="
chmod 755 /usr/local/bin/wmt-init 2>/dev/null
timeout 40 /usr/local/bin/wmt-init 2>&1
echo "trigger rc=$?"
sleep 1
echo "--- state after init ---"
echo "drivers: $(ls /sys/bus/platform/drivers/ | grep -iE 'wmt|mt-wifi' | tr '\n' ' ')"
echo "consys bound: $(ls /sys/bus/platform/devices/18070000.consys/driver 2>&1 | tail -1)"
echo "wifi bound:   $(ls /sys/bus/platform/devices/180f0000.wifi/driver 2>&1 | tail -1)"
echo "nodes: $(ls /dev/stpwmt /dev/wmtWifi /dev/wmtdetect 2>&1 | tr '\n' ' ')"

echo "=== WiFi function ON (write 1 to /dev/wmtWifi) ==="
( printf '1' > /dev/wmtWifi; echo "  write rc=$?" ) &
WP=$!
i=1
while [ $i -le 20 ]; do
	n=$(ls /sys/class/net/ | tr '\n' ' ')
	echo "t+${i}s net=[$n]"
	case "$n" in *wlan*) echo "*** WLAN0 APPEARED ***"; break;; esac
	sleep 1; i=$((i + 1))
done
wait $WP 2>/dev/null || true
sleep 2
echo "=== dmesg (last 45) ==="
dmesg | tail -45
echo "=== iw dev ==="
command -v iw >/dev/null && iw dev 2>&1 | head -20 || echo "(no iw)"
echo "=== firmware present ==="
ls -l /etc/firmware/ 2>&1 | head -15
