#!/bin/sh
# v168-gnssd-pipeline.sh -- the GNSS daemon, Round 90/91 edition.
#
#     mnld-lite-proxy proxy <secs> 0xfe            drives the DSP (MTK library)
#              | v168-nmea-fanout <sock> <tty>     publishes the NMEA
#
# Why not `mnld-lite serve`: in serve mode the MTK library's own
# "publish a text message" path called a NULL callback out of an uninitialised
# context and the process died with SIGSEGV as soon as the library had anything
# to say (core dump + disassembly: notes/round90-gnss-bringup-race.md sec.10).
# The proxy mode is the path that does not show it, so the fragile part runs in
# the process that is known to be stable and publishing is a separate,
# dependency-free program (v168-nmea-fanout).
#
# State handling (Round 91).  The library keeps its NVRAM state in
# <workdir>/mtkgps.dat and reads it back on the next start.  That state is
# *learned*, and a run that dies early can leave a state the next start refuses:
# measured on the phone, the very same binary + the very same state file work
# from one directory and crash from another, i.e. the failure is intermittent
# and the state is part of it.  Rather than debugging that in the library, the
# daemon never runs on the live state:
#
#     SEED    factory state (the phone's own nvram-derived state, read-only)
#     SAVED   state written back by the last *successful* session
#     WORK    throwaway directory the library actually runs in (tmpfs)
#
# Start:  WORK := SAVED if present, else SEED      (always a known-good state)
# Stop:   SAVED := WORK, but only if this session really published NMEA,
#         i.e. only good states are ever promoted.
#
# A crashed session therefore cannot poison anything, and the crash loop that
# used to follow a single bad start is gone.
#
# env: MNL_WORKDIR is ignored on purpose (see above); set MNL_SAVED / MNL_SEED /
# MNL_WORK to move the three directories.

set -u

SOCK=${1:-/run/v168-gnss.sock}
TTY=${2:-/dev/ttyGNSS0}

SAVED=${MNL_SAVED:-/var/lib/v168-gnss}
SEED=${MNL_SEED:-/var/lib/v168-gnss-seed}
WORK=${MNL_WORK:-/run/v168-gnss-work}
# the fan-out writes this the first time it publishes a sentence
STARTED="$WORK/.nmea-started"
STATE_FILES="mtkgps.dat cache.dat ARC.BIN BEE.BIN"

export LD_LIBRARY_PATH=/opt/armhf
export LD_PRELOAD=/opt/armhf/libsoftfpmath.so:/opt/armhf/libbionicthr.so:/opt/armhf/libbionicshim.so

prepare() {
	rm -rf "$WORK"
	mkdir -p "$WORK"
	if [ -s "$SAVED/mtkgps.dat" ]; then
		src="$SAVED"
	else
		src="$SEED"
	fi
	for f in $STATE_FILES; do
		[ -f "$src/$f" ] && cp -f "$src/$f" "$WORK/$f"
	done
	echo "gnssd: workdir $WORK from $src ($(ls "$WORK" 2>/dev/null | tr '\n' ' '))"
}

# only a session that actually produced NMEA has learned something worth keeping
promote() {
	[ -f "$STARTED" ] || { echo "gnssd: session did not publish NMEA, saved state left as is"; return; }
	mkdir -p "$SAVED"
	for f in $STATE_FILES; do
		[ -f "$WORK/$f" ] && cp -f "$WORK/$f" "$SAVED/$f"
	done
	echo "gnssd: promoted the state of this session to $SAVED"
}

trap 'promote' TERM INT

prepare
export MNL_WORKDIR="$WORK"
export V168_STARTED_MARKER="$STARTED"

/opt/armhf/ld-linux-armhf.so.3 --library-path /opt/armhf \
	/opt/armhf/mnld-lite-proxy proxy 86400 0xfe \
	| /opt/armhf/v168-nmea-fanout "$SOCK" "$TTY" &
child=$!

# forward the stop signal to both sides of the pipeline
wait $child
rc=$?
promote
exit $rc
