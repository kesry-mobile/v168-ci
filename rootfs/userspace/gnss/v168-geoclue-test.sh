#!/bin/sh
# GeoClue [network-nmea] acceptance: does a position reach the desktop stack?
#
# Method: the receiver cannot fix indoors, so the NMEA *source* is synthesised on
# the very socket GeoClue is configured to read (stationary 3D fix, correct
# checksums).  That isolates the part that has never been verified end to end:
# GeoClue2 -> [network-nmea] -> client.  The real receiver's own fix path is
# already proven (NMEA + gpsd TPV mode:3).
set -u
SOCK=/run/v168-gnss.sock
GEN=/opt/armhf/fake-nmea-fix.py

echo "== 0. clean up any earlier run"
pkill -f "[s]ocat .*v168-gnss.sock" 2>/dev/null
pkill -f "[f]ake-nmea-fix" 2>/dev/null
sleep 1

echo "== 1. free the socket (stop our daemon for the duration)"
systemctl stop v168-gnssd 2>/dev/null
systemctl reset-failed v168-gnssd 2>/dev/null
sleep 2
rm -f "$SOCK"

echo "== 2. serve the synthetic fix on $SOCK"
setsid socat UNIX-LISTEN:"$SOCK",fork,reuseaddr,mode=0660,group=geoclue \
	EXEC:"$GEN" >/var/lib/v168-gps/geoclue-socat.log 2>&1 &
sleep 2
ls -l "$SOCK"
echo "--- sample of what GeoClue will read:"
timeout 3 socat - UNIX-CONNECT:"$SOCK" 2>/dev/null | head -4

echo "== 3. restart GeoClue so it connects to this socket"
systemctl restart geoclue 2>/dev/null
sleep 4
systemctl is-active geoclue
echo "--- socat clients so far: $(grep -c 'EXEC' /var/lib/v168-gps/geoclue-socat.log 2>/dev/null || echo 0)"

echo "== 4. ask for a position with the demo client"
export XDG_RUNTIME_DIR=/run
timeout 45 /usr/libexec/geoclue-2.0/demos/where-am-i > /var/lib/v168-gps/geoclue-where-am-i.log 2>&1 &
wpid=$!
for i in $(seq 1 9); do
	sleep 5
	echo "--- t=$((i * 5))s"
	grep -aE "Latitude|Longitude|Accuracy|Client|error|Error|denied" /var/lib/v168-gps/geoclue-where-am-i.log 2>/dev/null | tail -4
	if grep -qa "Latitude" /var/lib/v168-gps/geoclue-where-am-i.log 2>/dev/null; then
		echo "GEOCLUE POSITION RECEIVED"
		break
	fi
done
wait $wpid 2>/dev/null

echo "== 5. geoclue journal"
journalctl -b -u geoclue --no-pager 2>/dev/null | tail -8

echo "== 6. restore"
pkill -f "[s]ocat .*v168-gnss.sock" 2>/dev/null
pkill -f "[f]ake-nmea-fix" 2>/dev/null
rm -f "$SOCK"
systemctl start v168-gnssd 2>/dev/null
sleep 8
systemctl restart geoclue 2>/dev/null
sleep 3
echo "daemon=$(systemctl is-active v168-gnssd) geoclue=$(systemctl is-active geoclue) gpsd=$(systemctl is-active gpsd)"
ls -l "$SOCK" /dev/ttyGNSS0 2>&1 | tail -2
echo STATE=geoclue-test-done
