#!/bin/sh
# v168-gnssd-setup.sh -- wire the V168 GNSS daemon into the location stack.
#
#   /opt/armhf/mnld-lite serve  ──┬── /run/v168-gnss.sock  -> GeoClue2
#                                 │      [network-nmea] nmea-socket=...
#                                 └── /dev/ttyGNSS0 (pty)  -> gpsd DEVICES=
#
# Idempotent: safe to run again after a package upgrade or a config reset.
# Run it on the phone (arm64 userspace, armhf daemon); it needs network once to
# install gpsd, the gpsd tools and GeoClue.
set -e

UNIT_SRC=/opt/armhf/v168-gnssd.service
UNIT_DST=/etc/systemd/system/v168-gnssd.service
GPSD_DROPIN=/etc/systemd/system/gpsd.service.d/v168-gnss.conf
GEOCLUE_CONF=/etc/geoclue/geoclue.conf

echo "== 1. packages"
need=""
# gpspipe/cgps/gpsmon are in gpsd-clients on Debian 13; gpsd-tools does not
# provide them (field finding: after this script ran, gpspipe was missing).
for p in gpsd gpsd-clients geoclue-2.0 socat; do
	dpkg -s "$p" >/dev/null 2>&1 || need="$need $p"
done
if [ -n "$need" ]; then
	echo "   installing:$need"
	DEBIAN_FRONTEND=noninteractive apt-get update -qq
	DEBIAN_FRONTEND=noninteractive apt-get install -y $need
else
	echo "   already installed"
fi

echo "== 2. daemon unit"
[ -f "$UNIT_SRC" ] || { echo "   $UNIT_SRC missing"; exit 1; }
install -m 0644 "$UNIT_SRC" "$UNIT_DST"

echo "== 2b. state directories (Round 91)"
# SEED is only ever read, SAVED is written back by a session that really
# published NMEA, WORK is the throwaway copy the library runs in -- see
# userspace/gnss/v168-gnssd-pipeline.sh for why the daemon never runs on the
# live state.
mkdir -p /var/lib/v168-gnss-seed /var/lib/v168-gnss /run/v168-gnss-work
if [ -z "$(ls -A /var/lib/v168-gnss-seed 2>/dev/null)" ]; then
	echo "   NOTE: /var/lib/v168-gnss-seed is empty.  The MTK library needs a"
	echo "         state from a previous *successful* session to validate a fix;"
	echo "         seed it once from the phone's own nvram or from Android's"
	echo "         /data/misc/gps (docs/27-GPS与GNSS.md, Round 86/90)."
fi

echo "== 3. gpsd: read NMEA from the daemon's pty"
cat > /etc/default/gpsd <<'EOF'
# V168: the receiver is /dev/gnss0 (MTK CONNSYS), reached through the MTK MNL
# library in v168-gnssd, which republishes NMEA on a pty.  gpsd only ever sees
# a plain serial-like NMEA stream.
START_DAEMON="true"
USBAUTO="false"
DEVICES="/dev/ttyGNSS0"
GPSD_OPTIONS="-n"
EOF
mkdir -p "$(dirname "$GPSD_DROPIN")"
cat > "$GPSD_DROPIN" <<'EOF'
[Unit]
# /dev/ttyGNSS0 only exists once the GNSS daemon has started.
After=v168-gnssd.service
#
# Round 90: deliberately NO "Wants=v168-gnssd.service" here.  gpsd starts at
# boot, so that Wants pulled the GNSS daemon in with it and the daemon opened
# /dev/gnss0 ~20 s after boot.  The MTK library gives up within a second at that
# point, and every retry nudges the WMT/STP transport towards a state only a
# cold boot clears (measured: 8 such opens on one boot).  Stock Android does not
# start GPS at boot either -- it starts it on demand.  Start the daemon on demand
# (systemctl start v168-gnssd, or userspace/gnss/v168-r90-acceptance.sh); gpsd
# is socket-activated and picks the tty up once it exists.
EOF

echo "== 4. GeoClue: take NMEA from the daemon's socket"
# Rewrite deterministically instead of appending: a blind append left *two*
# [network-nmea] groups after a second run (GKeyFile rejects duplicate groups),
# and GeoClue also waits on sources this port has no working hardware for (the
# Mozilla/beacondb WiFi lookup, ModemManager, CDMA).  So: switch those sources
# off and leave exactly one [network-nmea] that reads our socket.
cp -f "$GEOCLUE_CONF" "$GEOCLUE_CONF.bak-v168" 2>/dev/null || true
awk '
	/^\[/ {
		dis = ($0 ~ /^\[(3g|cdma|modem-gps|wifi|compass|static-source)\]$/)
		if ($0 == "[network-nmea]") {
			skip = 1
			next
		}
		skip = 0
		print
		next
	}
	skip { next }
	dis && /^enable=/ { print "enable=false"; dis = 0; next }
	{ print }
' "$GEOCLUE_CONF" > "$GEOCLUE_CONF.v168-new"
{
	echo ""
	echo "# --- V168: GNSS (MTK CONNSYS) via v168-gnssd ---"
	echo "[network-nmea]"
	echo "enable=true"
	echo "nmea-socket=/run/v168-gnss.sock"
} >> "$GEOCLUE_CONF.v168-new"
mv -f "$GEOCLUE_CONF.v168-new" "$GEOCLUE_CONF"
echo "   [network-nmea] groups: $(grep -c '^\[network-nmea\]' "$GEOCLUE_CONF")  $(grep -m1 '^nmea-socket=' "$GEOCLUE_CONF")"
echo "   NOTE: a GeoClue client is only answered once an agent authorises it --"
echo "         /usr/libexec/geoclue-2.0/demos/agent (geoclue-2-demo), else the"
echo "         client sits in \"waiting for agent\" until it times out."

echo "== 5. start"
systemctl daemon-reload
# Round 90: deliberately do NOT enable the daemon.  Starting the receiver is a
# user action (stock Android does the same); a daemon that comes up with the
# system opens /dev/gnss0 while WMT/STP is still initialising, and that is what
# repeatedly pushed the transport towards a state only a cold boot clears.
systemctl disable v168-gnssd.service 2>/dev/null || true
systemctl reset-failed v168-gnssd.service 2>/dev/null || true
systemctl enable --now gpsd.service geoclue.service
sleep 3
echo "   the receiver starts on demand:  systemctl start v168-gnssd.service"

echo "== 6. verify"
ls -l /run/v168-gnss.sock /dev/ttyGNSS0 2>&1 || true
for u in v168-gnssd gpsd geoclue; do
	printf '   %-12s %s\n' "$u" "$(systemctl is-active $u.service 2>&1)"
done
echo "   daemon log:"
journalctl -u v168-gnssd --no-pager -n 8 2>&1 | sed 's/^/     /'
echo "   gpsd devices:"
timeout 10 gpspipe -w 2>/dev/null | grep -m2 -E '"class":"DEVICE"|"class":"TPV"' | sed 's/^/     /' || \
	echo "     (no gpsd data yet -- expected indoors until the receiver has a fix)"
echo "STATE=v168-gnssd-setup-done"
