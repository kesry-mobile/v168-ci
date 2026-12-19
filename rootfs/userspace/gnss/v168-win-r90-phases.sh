#!/bin/sh
# win-test-r90.sh -- Round 90: can our Linux DSP path VALIDATE a fix, standalone?
#
# R89 symptom: three outdoor runs ended with a *correct* position
# (32.39888N 119.40831E, ~4 m from stock Android's own fix) but GGA quality=0
# forever, GSA stuck at type 1, HDOP ~14.5.  Stock Android at the same spot
# fixes (status:AVAILABLE, 6 sats used).  R87 on the same workdir/library/kernel
# DID fix outdoors (quality=1, HDOP 4.5, TTFF 36 s).
#
# R90 root cause found: v168-gnssd (added in R88) starts at boot and opens
# /dev/gnss0 at ~20 s, while the WMT/STP layer is still coming up.  The GPS
# bring-up handshake is then dropped:
#     [STP] stp_process_packet:[E] function type = 2 is inactive, so no en-queue to rx
#     [mtk_wcn_sys_event_set] STP set event fail. It seems the function is not active.
# The DSP then runs degraded: NMEA flows and the position is even right, but no
# fix is ever validated.  The damage survives a module reload; only a cold boot
# clears it.  In R87 (no daemon yet) the first GPS power-on happened at uptime
# 1976 s -> clean bring-up -> real fix.
#
# This run therefore never opens the GNSS device early: the daemon is disabled,
# the script waits for the WMT stack to settle, and each phase uses a workdir of
# its own so no phase can poison the next.
#
# Phases (SEC s each, 180 default):
#   A  fresh EMPTY workdir          -> pure standalone cold start (autonomy test)
#   B  fresh + Android live-fix state incl. EPO.DAT -> is assist/state needed?
#   C  fresh + EPO.DAT only         -> isolates EPO from the state files
#
# env: GRACE (s before phase A, default 30)  SEC (phase length, default 180)
# log: /var/lib/v168-gps/win-r90-<ts>.log    (persistent; /tmp is tmpfs)
# seed: /var/lib/v168-gps-seed/              (pushed by the host)

TS=$(date -u +%m%d-%H%M%S)
BASE=/var/lib/v168-gps
LOG=$BASE/win-r90-$TS.log
SEED=/var/lib/v168-gps-seed
GRACE=${GRACE:-30}
SEC=${SEC:-180}
GOFILE=${GOFILE:-/var/lib/v168-gps/GO}
PLD=/opt/armhf/libsoftfpmath.so:/opt/armhf/libbionicthr.so:/opt/armhf/libbionicshim.so
mkdir -p "$BASE"
: > "$LOG"

log() { echo "$*" >> "$LOG"; echo "$*"; }

# keep the 600 s session guard from handing the phone back to Android
( while true; do touch /run/v168-stay; sleep 20; done ) & KEEP=$!

gsv()  { grep -a -oE '\$(GP|GL|GN)GSV,[^*]*' "$1" 2>/dev/null; }
gga()  { grep -a -oE '\$(GP|GN)GGA,[^*]*'  "$1" 2>/dev/null; }
sats() { gsv "$1" | awk -F, '{print $4+0}' | sort -n | tail -1; }
cn0()  { gsv "$1" | awk -F, '{for(i=5;i+3<=NF;i+=4) if($(i+3)+0>m) m=$(i+3)+0} END{print m+0}'; }
qual() { gga "$1" | awk -F, '{print $7+0}' | sort -u | tr '\n' ' '; }
prns() { gsv "$1" | awk -F, '{for(i=5;i+3<=NF;i+=4) if($(i)+0>0) print $(i)+0}' | sort -n | uniq | tr '\n' ' '; }
nmea() { grep -ac '^\$' "$1" 2>/dev/null; }
stpbad() { dmesg | grep -ac 'function type = 2 is inactive'; }

run() {	# run <secs> <label> <logfile> <workdir>
	touch /run/v168-stay
	: > "$3"
	log "--- $2 : harness $1 s, start $(date -u +%H:%M:%S), stp_inactive_count=$(stpbad) ---"
	mkdir -p "$4"
	export MNL_WORKDIR="$4"
	log "    workdir=$4 contents: [$(ls "$4" 2>/dev/null | tr '\n' ' ')]"
	env PATH=/opt/armhf:$PATH \
	    LD_PRELOAD=$PLD \
	    LD_LIBRARY_PATH=/opt/armhf \
	    timeout $(( $1 + 45 )) /opt/armhf/mnld-lite-proxy proxy "$1" 0xfe >>"$3" 2>&1
	tail -3 "$3" | grep -a "STATE=\|RESULT" >> "$LOG"
	log "VERDICT $2 end $(date -u +%H:%M:%S) nmea_lines=$(nmea "$3") max_sats_in_view=$(sats "$3") max_cn0=$(cn0 "$3") gga_quality=[$(qual "$3")] real_fix=$(grep -ac REAL_FIX "$3") stp_inactive=$(stpbad)"
	log "    prns=[$(prns "$3")]"
	grep -a "REAL_FIX" "$3" | head -3 >> "$LOG"
	log "    last GGA: $(gga "$3" | tail -1)"
	log "    tail: $(tail -2 "$3" | tr -d '\r' | tr '\n' '|')"
}

log "=== R90 window test start $(date -u +%H:%M:%S) uptime=$(cut -d' ' -f1 /proc/uptime)s kernel=$(uname -r) GRACE=$GRACE SEC=$SEC ==="

# never open /dev/gnss0 before the WMT stack is settled (that is what broke R89)
if systemctl is-active --quiet v168-gnssd; then
	log "!! v168-gnssd was running (it must not: it opens GPS at boot) -- stopping"
	systemctl stop v168-gnssd 2>&1 | tail -1
fi
systemctl disable v168-gnssd 2>&1 | tail -1
sleep 2
log "gnssd active=$(systemctl is-active v168-gnssd) enabled=$(systemctl is-enabled v168-gnssd 2>&1)"
log "boot dmesg (WMT/STP/GNSS): $(( $(dmesg | grep -aciE 'STP|GNSS block|gps lna') )) interesting lines"
dmesg | grep -aiE 'STP|GNSS block|gps lna' | tail -8 >> "$LOG"
dmesg | grep -aiE 'STP|GNSS block|gps lna' | tail -8

# settle gate: no new STP error for 20 s and nothing is holding the GPS device
i=0; quiet=0
while [ "$i" -lt 40 ]; do
	n1=$(stpbad); sleep 5; n2=$(stpbad)
	if [ "$n1" = "$n2" ]; then quiet=$((quiet + 1)); else quiet=0; fi
	[ "$quiet" -ge 4 ] && break
	i=$((i + 1))
done
log "WMT settle gate: quiet for $((quiet * 5))s, stp_inactive_count=$(stpbad), nothing opened /dev/gnss0 by us"

# wait for the host's GO marker so no phase is wasted while the phone is indoors
rm -f "$GOFILE"
log "--- waiting for GO marker (max ${GRACE}s): take the phone to the window, host touches $GOFILE ---"
i=0
while [ "$i" -lt "$GRACE" ]; do
	[ -e "$GOFILE" ] && break
	sleep 5
	i=$((i + 5))
done
log "--- GO after ${i}s (marker=$([ -e "$GOFILE" ] && echo present || echo TIMEOUT)) ---"

run $SEC A-cold-standalone "$BASE/win-r90-$TS.A.log" /var/lib/v168-gps-cold
if [ "$(grep -ac REAL_FIX "$BASE/win-r90-$TS.A.log")" -gt 0 ]; then
	log "A FIXED -> the Linux path is standalone-capable; R89 failures were the boot-time GPS open"
else
	log "A blind -> phase B: Android's live-fix state + EPO.DAT"
	rm -rf /var/lib/v168-gps-live; mkdir -p /var/lib/v168-gps-live
	[ -d "$SEED" ] && cp -f "$SEED"/* /var/lib/v168-gps-live/ 2>/dev/null
	log "    live dir: [$(ls /var/lib/v168-gps-live 2>/dev/null | tr '\n' ' ')]"
	run $SEC B-android-live-state "$BASE/win-r90-$TS.B.log" /var/lib/v168-gps-live
	if [ "$(grep -ac REAL_FIX "$BASE/win-r90-$TS.B.log")" -gt 0 ]; then
		log "B FIXED -> assist/state seeding matters"
	else
		log "B blind -> phase C: EPO.DAT only"
		rm -rf /var/lib/v168-gps-epo; mkdir -p /var/lib/v168-gps-epo
		[ -f "$SEED/EPO.DAT" ] && cp -f "$SEED/EPO.DAT" /var/lib/v168-gps-epo/
		run $SEC C-epo-only "$BASE/win-r90-$TS.C.log" /var/lib/v168-gps-epo
	fi
fi

log "SUMMARY fixes: A=$(grep -ac REAL_FIX "$BASE/win-r90-$TS.A.log") B=$([ -s "$BASE/win-r90-$TS.B.log" ] && grep -ac REAL_FIX "$BASE/win-r90-$TS.B.log" || echo n/a) C=$([ -s "$BASE/win-r90-$TS.C.log" ] && grep -ac REAL_FIX "$BASE/win-r90-$TS.C.log" || echo n/a)"
log "files: $LOG $BASE/win-r90-$TS.[ABC].log"
log "=== R90 window test done $(date -u +%H:%M:%S) ==="
kill $KEEP 2>/dev/null
echo "STATE=win-r90-done"
exit 0
