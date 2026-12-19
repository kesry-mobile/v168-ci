#!/bin/sh
# Outdoor GNSS acceptance monitor (Round 91 final).
# Captures the daemon's NMEA continuously and logs time-to-first-fix, satellite
# count, HDOP, max CN0 and gpsd's own TPV, so the run can be judged afterwards.
set -u
LOG=/var/lib/v168-gps/outdoor-r91.log
CAP=/run/nmea-cap.txt
mkdir -p /var/lib/v168-gps
: >"$CAP"
: >"$LOG"

# reconnect when the daemon restarts (it publishes to a socket that comes and goes)
setsid sh -c 'while :; do socat - UNIX-CONNECT:/run/v168-gnss.sock >> /run/nmea-cap.txt 2>/dev/null; sleep 1; done' >/dev/null 2>&1 &

start=$(date +%s)
fixed=0
post=0
i=0
while [ $i -lt 180 ]; do
	i=$((i + 1))
	touch /run/v168-stay
	el=$(( $(date +%s) - start ))
	gga=$(grep -a '\$..GGA' "$CAP" 2>/dev/null | tail -1)
	q=$(printf '%s' "$gga" | cut -d, -f7)
	sats=$(printf '%s' "$gga" | cut -d, -f8)
	hdop=$(printf '%s' "$gga" | cut -d, -f9)
	lat=$(printf '%s' "$gga" | cut -d, -f3-6)
	gsa=$(grep -a '\$..GSA' "$CAP" 2>/dev/null | tail -1)
	used=$(printf '%s' "$gsa" | cut -d, -f3)
	maxcno=$(awk -F, '/\$..GSV/ {for (i = 8; i <= NF; i += 4) if ($i + 0 > m) m = $i + 0} END {print m + 0}' "$CAP" 2>/dev/null)
	tpv=$(timeout 2 gpspipe -w 2>/dev/null | grep -m1 '"class":"TPV"')
	echo "$(date -Is) t=${el}s daemon=$(systemctl is-active v168-gnssd) restarts=$(systemctl show -p NRestarts --value v168-gnssd) gga_q=${q:-none} sats=${sats:-none} hdop=${hdop:-none} gsa_type=${used:-none} maxcno=${maxcno:-0} bytes=$(wc -c < "$CAP")" >>"$LOG"
	echo "   gga=[${gga:-none}]" >>"$LOG"
	echo "   pos=[${lat:-none}] tpv=[${tpv:-none}]" >>"$LOG"
	echo "   driver: $(dmesg | grep -E 'firmware spoke' | tail -1)" >>"$LOG"

	if [ -n "${q:-}" ] && [ "$q" != "0" ]; then
		if [ $fixed -eq 0 ]; then
			fixed=1
			echo "REAL_FIX quality=$q at t=${el}s sats=$sats hdop=$hdop pos=$lat" >>"$LOG"
		fi
		post=$((post + 1))
		[ $post -ge 6 ] && break
	fi
	sleep 10
done
echo "MONITOR_END fixed=$fixed" >>"$LOG"
