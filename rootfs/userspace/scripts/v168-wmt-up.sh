#!/bin/sh
# V168 vendor half of the WiFi bring-up: the MT6625 is behind MediaTek's WMT
# transport, so the kernel side needs two userspace steps that no generic
# distro unit can express:
#
#   1. wmt-launcher (its own unit) has to be *running* before the WMT power-on
#      happens: /dev/stpwmt only becomes available once the WMT init runs, so
#      the launcher cannot pre-open it - it has to sit in its retry loop,
#      ready to answer. The kernel asks for the patch over /dev/stpwmt as soon
#      as wmt-up opens /dev/wmtWifi and only waits ~2 s, so a launcher that
#      starts after wmt-up misses the request: the kernel then fails with
#      "patch info perpare fail(-1)" -> "WMT turn on WIFI fail!" and no netdev
#      is ever registered. (Observed on a clean boot, round 19.)
#   2. wmt-up pushes the WMT HIF/STP configuration and then has to keep
#      /dev/wmtWifi open: the driver tears the netdev down on the last close.
#
# Everything after this point is stock systemd (NetworkManager owns
# wpa_supplicant and DHCP).
set -u

IF=mt6625_0
LOG=/var/log/v168-wmt.log
MODULES="libarc4 cfg80211 mac80211 mtk_stp_wmt_soc mtk_wmt_wifi_soc wlan_gen2 mtk_wmt_detect"
LAUNCHER_WAIT=30
NETDEV_WAIT=30
ATTEMPTS=3

exec >>"$LOG" 2>&1
echo "=== v168-wmt-up $(date -u 2>/dev/null) ==="

say() { echo "$@"; echo "$@" >/dev/console 2>/dev/null || true; }

# --- modules (belt and braces: modules-load.d normally did this already) ---
for m in $MODULES; do
	if ! grep -q "^$m " /proc/modules; then
		modprobe "$m" && say "v168-wmt: modprobe $m"
	fi
done

i=0
while [ ! -e /dev/wmtdetect ] && [ $i -lt 30 ]; do i=$((i + 1)); sleep 1; done
[ -e /dev/wmtdetect ] || { say "v168-wmt: no /dev/wmtdetect"; exit 1; }

# --- the launcher must be up before we trigger the WMT power-on -----------
i=0
until pgrep -f '/usr/local/bin/wmt-launcher' >/dev/null 2>&1; do
	i=$((i + 1))
	if [ $i -ge "$LAUNCHER_WAIT" ]; then
		say "v168-wmt: no wmt-launcher after ${LAUNCHER_WAIT}s, continuing"
		break
	fi
	sleep 1
done
[ $i -lt "$LAUNCHER_WAIT" ] && say "v168-wmt: wmt-launcher running (after ${i}s)"

start_wmt_up() {
	if ! pgrep -f '/usr/local/bin/wmt-up' >/dev/null 2>&1; then
		setsid /usr/local/bin/wmt-up >/var/log/v168-wmt-up.log 2>&1 </dev/null &
		say "v168-wmt: started wmt-up"
		sleep 2
	fi
}

# --- power on and wait for the netdev; retry a failed WMT bring-up ---------
attempt=1
ready=0
while [ $attempt -le "$ATTEMPTS" ]; do
	start_wmt_up
	i=0
	while [ ! -d /sys/class/net/$IF ] && [ $i -lt "$NETDEV_WAIT" ]; do
		i=$((i + 1))
		sleep 1
	done
	if [ -d /sys/class/net/$IF ]; then
		ready=1
		say "v168-wmt: $IF ready (attempt $attempt, ${i}s)"
		break
	fi
	say "v168-wmt: $IF missing after ${NETDEV_WAIT}s (attempt $attempt)"
	# a failed WMT power-on leaves wmt-up exiting on its own; kill only if stuck
	pkill -f '/usr/local/bin/wmt-up' >/dev/null 2>&1 && sleep 1
	attempt=$((attempt + 1))
	sleep 3
done

[ "$ready" = 1 ] || { say "v168-wmt: $IF never appeared"; exit 1; }

ip link set $IF up
say "v168-wmt: $IF ready"
