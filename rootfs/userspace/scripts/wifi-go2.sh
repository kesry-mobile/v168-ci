#!/bin/sh
# V168/MT6735 fresh-boot WiFi bring-up (vendor connectivity stack).
#
# Order matters: the userspace patch-search launcher MUST be running before
# the chip is powered on, because the kernel asks *userspace* for the
# firmware patch list ("srh_patch") while powering CONNSYS up.
set -u
M=/usr/lib/modules/$(uname -r)
echo "=== kernel $(uname -r), uptime $(cut -d' ' -f1 /proc/uptime) ==="

echo "=== [1] start patch-search launcher ==="
if ! pidof wmt-launcher >/dev/null 2>&1; then
	/usr/local/bin/wmt-launcher -v > /tmp/wl.out 2>&1 &
	sleep 1
fi
pidof wmt-launcher >/dev/null 2>&1 && echo "  launcher pid $(pidof wmt-launcher)" || echo "  LAUNCHER NOT RUNNING"

echo "=== [2] insmod vendor connectivity modules ==="
for m in libarc4 cfg80211 mac80211 mtk_stp_wmt_soc mtk_wmt_wifi_soc wlan_gen2 mtk_wmt_detect; do
	/usr/bin/busybox insmod $M/$m.ko 2>&1
	echo "  $m rc=$?"
done
sleep 1
echo "  nodes: $(ls /dev/stpwmt /dev/wmtWifi /dev/wmtdetect 2>&1 | tr '\n' ' ')"

echo "=== [3] power on CONNSYS + WiFi ==="
dmesg -C 2>/dev/null || true
timeout 200 /usr/local/bin/wmt-up 2>&1
echo "  wmt-up rc=$?"
sleep 2

echo "=== [4] launcher log ==="
tail -25 /var/log/v168-wmt-launcher.log 2>&1

echo "=== [5] dmesg ==="
dmesg | tail -70

echo "=== [6] net devices ==="
ls /sys/class/net/
