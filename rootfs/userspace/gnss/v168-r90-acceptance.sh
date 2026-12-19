#!/bin/sh
# r90-acceptance.sh -- Round 90 acceptance: start the daemon only after the
# WMT/STP transport has settled (never at boot, which is what broke R89), then
# watch for a real fix through gpsd.
#
# Why not at boot: opening /dev/gnss0 ~24 s after boot makes the MTK library
# give up within a second (and each failure nudges the transport towards the
# wedged state that needs a cold boot).  Stock Android never starts GPS at boot
# either -- it starts on demand.  Empirically a start minutes after boot is
# clean; this script waits for uptime >= SETTLE seconds.
#
# env: SETTLE (default 240)  WATCH (5 s ticks to watch for a fix, default 144 = 12 min)
BASE=/var/lib/v168-gps
LOG=$BASE/r90-acceptance.log
SETTLE=${SETTLE:-240}
WATCH=${WATCH:-144}

log() { echo "$*" >> "$LOG"; echo "$*"; }
: > "$LOG"
log "=== R90 acceptance start $(date -u +%H:%M:%S) uptime=$(cut -d. -f1 /proc/uptime)s (settle=${SETTLE}s) ==="

# keep the 600 s session guard from handing the phone back to Android
( while true; do touch /run/v168-stay; sleep 20; done ) & KEEP=$!

while :; do
	u=$(cut -d. -f1 /proc/uptime)
	[ "$u" -ge "$SETTLE" ] && break
	sleep 10
done
log "--- settled: uptime=${u}s, starting the daemon ---"
log "dmesg before start: stp_inactive=$(dmesg | grep -ac 'function type = 2 is inactive') gnss_power_lines=$(dmesg | grep -ac 'GNSS block powered')"

systemctl start v168-gnssd
sleep 25
log "gnssd=$(systemctl is-active v168-gnssd) NRestarts=$(systemctl show -p NRestarts --value v168-gnssd)"
log "dmesg after start: $(dmesg | grep -aiE 'GNSS block' | tail -2 | tr '\n' '|')"
log "stp_inactive now=$(dmesg | grep -ac 'function type = 2 is inactive')"

n=0
for i in $(seq 1 12); do
	n=$(timeout 2 cat /run/v168-gnss.sock 2>/dev/null | grep -ac '^\$')
	log "  NMEA on the socket: $n lines in 2 s"
	[ "$n" -gt 0 ] && break
	sleep 5
done
[ "$n" -gt 0 ] && log "RESULT daemon-publishing=yes" || log "RESULT daemon-publishing=no (stop here)"

# gpsd: bring it up now that /dev/ttyGNSS0 exists (it is socket-activated otherwise)
systemctl start gpsd
sleep 6
log "gpsd=$(systemctl is-active gpsd)  $(timeout 4 gpspipe -w 2>/dev/null | grep -a -m1 TPV)"

log "--- watching for a fix (mode 2/3) for up to $((WATCH * 5))s ---"
FIX=""
for i in $(seq 1 "$WATCH"); do
	t=$(timeout 3 gpspipe -w 2>/dev/null | grep -a TPV | tail -1)
	case "$t" in
	*'"mode":2'*|*'"mode":3'*)
		FIX="$t"
		log "FIX at $(date -u +%H:%M:%S): $t"
		break
		;;
	esac
	if [ $((i % 24)) -eq 0 ]; then
		log "  still ${t:-<no TPV>}"
		log "  dmesg: $(dmesg | grep -aiE 'GNSS block' | tail -1)"
	fi
	sleep 5
done
[ -n "$FIX" ] || log "no mode>=2 within $((WATCH * 5))s"

log "--- summary ---"
log "gnssd=$(systemctl is-active v168-gnssd) NRestarts=$(systemctl show -p NRestarts --value v168-gnssd) stp_inactive=$(dmesg | grep -ac 'function type = 2 is inactive')"
log "last GGA: $(timeout 2 cat /run/v168-gnss.sock 2>/dev/null | grep -a -o 'GGA,[^*]*' | tail -1)"
log "=== R90 acceptance end $(date -u +%H:%M:%S) ==="
kill $KEEP 2>/dev/null
echo "STATE=r90-acceptance-done"
exit 0
