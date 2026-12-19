#!/bin/sh
# v168-earlyopen-probe.sh -- Round 91 field harness (test only, non-blocking).
#
# Purpose: exercise mtk_gnss_open() in the window *before* the MTK connectivity
# core (WMT/STP) is up, and record what it does.  Expected, with the Round 91
# driver: `-EAGAIN` ("Resource temporarily unavailable") with nothing powered and
# no STP frame dropped.  Once the core is up, the same open succeeds instead
# (read then blocks and the harness's own timeout fires) -- that contrast is the
# proof that the failure is transient and not a dead device.
#
# Why it does its own modprobe: in this port gnss-mtk-connsys is loaded by
# v168-wmt.service, so /dev/gnss0 only appears *after* the bring-up we want to
# race.  Waiting for dev-gnss0.device while also being ordered before
# v168-wmt.service is unsatisfiable, and an earlier version of this harness sat
# in that queue and never ran (systemd job pending for the whole boot).
#
# Non-blocking by construction: the unit forks this script and returns, so no
# target waits for it.  An earlier version ran synchronously before
# sysinit.target and pushed userspace startup from ~9 s to 2 min 41 s.
set -u
LOG=/run/v168-earlyopen.log
DEV=/dev/gnss0

snap() { dmesg 2>/dev/null | grep -c "$1"; }

{
	echo "=== probe start $(date -Is) uptime=$(cut -d. -f1 /proc/uptime)"
	modprobe gnss-mtk-connsys 2>/dev/null
	i=0
	while [ ! -e "$DEV" ] && [ $i -lt 40 ]; do
		i=$((i + 1))
		sleep 1
	done
	echo "--- device: $(ls -l "$DEV" 2>&1)"

	on_before=$(snap "GNSS block powered on")
	stp_before=$(snap "function type = 2 is inactive")
	i=0
	while [ $i -lt 30 ]; do
		i=$((i + 1))
		ts=$(date +%H:%M:%S)
		err=$(timeout 2 head -c 1 "$DEV" 2>&1 >/dev/null)
		rc=$?
		echo "attempt=$i t=$ts rc=$rc err=[$err]"
		case "$err" in
		*"Resource temporarily unavailable"*) : ;;	# -EAGAIN, as designed
		"") echo "   -> open succeeded and data flowed" ;;
		esac
		sleep 2
	done
	echo "--- powered_on delta=$(($(snap "GNSS block powered on") - on_before)) stp_inactive delta=$(($(snap "function type = 2 is inactive") - stp_before))"
	echo "=== probe end $(date -Is) uptime=$(cut -d. -f1 /proc/uptime)"
	dmesg -T 2>/dev/null | grep -iE "gnss|stp transport" | tail -12
} >>"$LOG" 2>&1
