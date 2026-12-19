#!/bin/sh
# v168-network-setup.sh -- install the port's network fixes.
#
# Only one thing so far, but it is the difference between "the phone is
# reachable" and "ssh to the phone times out":
#
#   WiFi power save must be off.  With it on, the MT6625 in this port cannot be
#   reached from the LAN while everything on the phone looks healthy (address,
#   route, sshd listening, no firewall, no beacon loss, and the phone itself
#   reaching the host at 0% loss) -- measured host->phone 50% packet loss, ~95 ms
#   RTT and ssh timeouts; with power save off, 20/20 packets, 0% loss, 2-9 ms.
#   The WMT power-save handshake the driver relies on is not working here either
#   ("[STP] mtk_wcn_stp_psm_enable:[W] STP Not Ready, Dont do Sleep/Wakeup"), so
#   this is a driver-level gap, not a tuning preference.
#
# Idempotent: safe to re-run.  See docs/28-GNSS-and-gpsd-desktop.md section 10.
set -e

SRC=$(dirname "$0")/99-v168-wifi-powersave.conf
DST=/etc/NetworkManager/conf.d/99-v168-wifi-powersave.conf

echo "== 1. WiFi power save off (NetworkManager)"
mkdir -p /etc/NetworkManager/conf.d
install -m 0644 "$SRC" "$DST"
systemctl reload NetworkManager 2>/dev/null || systemctl restart NetworkManager 2>/dev/null || true

# the running profile keeps its own copy of the setting, so set it there too
i=0
while [ ! -d /sys/class/net/mt6625_0 ] && [ $i -lt 30 ]; do
	i=$((i + 1))
	sleep 1
done
if [ -d /sys/class/net/mt6625_0 ]; then
	iw dev mt6625_0 set power_save off 2>/dev/null || true
	con=$(nmcli -t -f NAME,TYPE con show --active 2>/dev/null | awk -F: '$2 == "802-11-wireless" {print $1; exit}')
	if [ -n "${con:-}" ]; then
		nmcli con modify "$con" wifi.powersave 2 2>/dev/null || true
		nmcli con up "$con" >/dev/null 2>&1 || true
	fi
fi

echo "== 2. verify"
echo "   conf:       $(ls -l "$DST" | awk '{print $5" bytes"}')"
if [ -d /sys/class/net/mt6625_0 ]; then
	echo "   power_save: $(iw dev mt6625_0 get power_save 2>/dev/null | sed 's/^Power save: //')"
	echo "   address:    $(ip -4 -br a show mt6625_0 | awk '{print $3}')"
fi
echo "STATE=v168-network-setup-done"
