#!/bin/sh
# win-r90b-isolate.sh -- Round 90b: which assist artefact enables the fix?
#
# Same session, same sky: phase A (empty workdir) had 5 sats at 43.6 dB-Hz,
# fix_ready=1, but GGA quality stayed 0 and the position was garbage; phase B
# (fresh dir seeded from Android's just-validated /data/misc/gps) fixed within
# the phase (quality 6, 32.399070N 119.408263E, 7 sats).  The difference is only
# the workdir contents, so isolate them:
#   C  EPO.DAT only            (the network-downloaded predicted ephemeris)
#   D  state files, no EPO     (mtkgps.dat/cache.dat/ARC.BIN/BEE.BIN)
#
# env: SEC (phase length, default 180)  log: /var/lib/v168-gps/win-r90b-<ts>.log

TS=$(date -u +%m%d-%H%M%S)
BASE=/var/lib/v168-gps
LOG=$BASE/win-r90b-$TS.log
SEED=/var/lib/v168-gps-seed
SEC=${SEC:-180}
PLD=/opt/armhf/libsoftfpmath.so:/opt/armhf/libbionicthr.so:/opt/armhf/libbionicshim.so
: > "$LOG"

log() { echo "$*" >> "$LOG"; echo "$*"; }
( while true; do touch /run/v168-stay; sleep 20; done ) & KEEP=$!

stat_of() {
	echo "    nmea_gga=$(grep -ac 'GGA' "$1") sats_max=$(grep -a -o 'GSV,[^*]*' "$1" | awk -F, '{print $4+0}' | sort -n | tail -1) cn0_max=$(grep -a -o 'GSV,[^*]*' "$1" | awk -F, '{for(i=5;i+3<=NF;i+=4) if($(i+3)+0>m) m=$(i+3)+0} END{print m+0}') real_fix=$(grep -ac REAL_FIX "$1")"
	echo "    first REAL_FIX: $(grep -a REAL_FIX "$1" | head -1)"
	echo "    last GGA: $(grep -a -o 'GGA,[^*]*' "$1" | tail -1)"
	echo "    tail: $(tail -2 "$1" | tr -d '\r' | tr '\n' '|')"
}

run() {	# run <label> <workdir> <secs>   (workdir must already be prepared)
	touch /run/v168-stay
	L="$BASE/win-r90b-$TS.$1.log"
	: > "$L"
	log "--- $1 : $3 s, start $(date -u +%H:%M:%S), workdir=$2 [$(ls "$2" 2>/dev/null | tr '\n' ' ')] ---"
	env PATH=/opt/armhf:$PATH \
	    LD_PRELOAD=$PLD \
	    LD_LIBRARY_PATH=/opt/armhf \
	    MNL_WORKDIR="$2" \
	    timeout $(( $3 + 45 )) /opt/armhf/mnld-lite-proxy proxy "$3" 0xfe >> "$L" 2>&1
	stat_of "$L" >> "$LOG"
	stat_of "$L"
	log "    VERDICT $1 real_fix=$(grep -ac REAL_FIX "$L") quality=[$(grep -a -o 'GGA,[^*]*' "$L" | awk -F, '{print $7+0}' | sort -u | tr '\n' ' ')]"
}

log "=== R90b assist isolation start $(date -u +%H:%M:%S) uptime=$(cut -d' ' -f1 /proc/uptime)s SEC=$SEC ==="
log "seed dir: [$(ls "$SEED" 2>/dev/null | tr '\n' ' ')]"

# C: EPO.DAT only
mkdir -p /var/lib/v168-gps-epo
cp -f "$SEED/EPO.DAT" /var/lib/v168-gps-epo/ 2>/dev/null
run C-epo-only /var/lib/v168-gps-epo "$SEC"

# D: state files only, no EPO
mkdir -p /var/lib/v168-gps-state
for f in mtkgps.dat cache.dat ARC.BIN BEE.BIN; do cp -f "$SEED/$f" /var/lib/v168-gps-state/ 2>/dev/null; done
run D-state-no-epo /var/lib/v168-gps-state "$SEC"

# E: the state our own successful B session wrote (self-produced good state)
if [ -s /var/lib/v168-gps-live/mtkgps.dat ]; then
	mkdir -p /var/lib/v168-gps-ownstate
	for f in mtkgps.dat cache.dat ARC.BIN BEE.BIN; do cp -f "/var/lib/v168-gps-live/$f" /var/lib/v168-gps-ownstate/ 2>/dev/null; done
	run E-our-own-b-state /var/lib/v168-gps-ownstate "$SEC"
fi

log "=== R90b done $(date -u +%H:%M:%S) ==="
kill $KEEP 2>/dev/null
echo "STATE=r90b-done"
exit 0
