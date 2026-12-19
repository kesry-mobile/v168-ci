#!/bin/sh
# Wait for the supplicant to finish the 4-way handshake, then lease an
# address with busybox udhcpc. This rootfs has no systemd-resolved, so
# udhcpc also writes /etc/resolv.conf (see v168-udhcpc.sh).
set -u

IF=mt6625_0
WPACLI=/usr/sbin/wpa_cli
UDHCPC_SCRIPT=/usr/local/lib/v168-udhcpc.sh
LOG=/var/log/v168-dhcp.log

exec >>"$LOG" 2>&1
echo "=== v168-dhcp $(date -u 2>/dev/null) ==="

say() { echo "$@"; echo "$@" >/dev/console 2>/dev/null || true; }

i=0
STATE=""
while [ $i -lt 40 ]; do
    STATE=$("$WPACLI" -i $IF status 2>/dev/null | sed -n 's/^wpa_state=//p')
    [ "$STATE" = "COMPLETED" ] && break
    i=$((i + 1))
    sleep 2
done
say "v168-dhcp: wpa_state=$STATE"
[ "$STATE" = "COMPLETED" ] || exit 0

if ip -4 addr show $IF | grep -q 'inet '; then
    ip addr flush dev $IF
fi

busybox udhcpc -i $IF -s "$UDHCPC_SCRIPT" -q -t 10 -T 3
sleep 1
ip -4 addr show $IF | grep -q 'inet ' && say "v168-dhcp: leased" || say "v168-dhcp: no lease"
ip route
