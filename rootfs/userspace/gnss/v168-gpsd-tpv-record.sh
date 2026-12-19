#!/bin/sh
# gpsd-tpv-record.sh -- record gpsd's own view of the receiver forever.
#
# Why: the receiver can produce a 3D fix while gpsd says nothing useful, and the
# only way to prove the desktop side saw it is to keep gpsd's TPV stream.  gpsd
# does not log to the journal, so nothing is provable after the fact otherwise.
#
# Also refreshes /run/v168-stay, because a long outdoor run must not fall back to
# Android halfway through.
LOG=/var/lib/v168-gps/gpsd-tpv.log
mkdir -p /var/lib/v168-gps
while :; do
	touch /run/v168-stay
	gpspipe -w >>"$LOG" 2>/dev/null
	sleep 2
done
