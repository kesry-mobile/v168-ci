#!/bin/sh
# PORT(v168): install the power/battery side of the port into a running Linux
# root filesystem (or into a rootfs mounted from v168-rootfs.img).
#
#   usage: sh install-power.sh [-n]        (-n = dry run, show what would happen)
#
# What it does, idempotently:
#   1. /usr/local/sbin/v168-battguard            low battery guard
#   2. /etc/systemd/system/v168-battguard.service
#   3. /etc/systemd/system.conf.d/v168-watchdog.conf
#   4. /etc/modules-load.d/v168-power.conf       charger + battery modules
#      (replaces the older v168-charger.conf so nothing loads twice)
#   5. copies any *.ko next to this script into /lib/modules/$(uname -r)/ and
#      runs depmod
#   6. enables and starts v168-battguard
#   7. installs verify-power.sh, the one shot regression check
# Nothing here touches the devicetree or the kernel image: if the DTB does not
# describe the charger (onnn,ncp1854 at 0x36) or the PMIC battery monitor, the
# modules simply fail to bind and everything else keeps working.
set -eu

DRY=0
[ "${1:-}" = "-n" ] && DRY=1

SRC=$(cd "$(dirname "$0")" && pwd)
KREL=$(uname -r)
MODDIR=/lib/modules/$KREL

run() {
	if [ "$DRY" = 1 ]; then
		echo "  [dry] $*"
	else
		"$@"
	fi
}

echo "== v168 power/battery install (kernel $KREL, source $SRC) =="

echo "1. battery guard script"
run install -m 0755 "$SRC/v168-battguard" /usr/local/sbin/v168-battguard

echo "2. battery guard unit"
run install -m 0644 "$SRC/v168-battguard.service" /etc/systemd/system/v168-battguard.service

echo "3. systemd hardware watchdog"
run mkdir -p /etc/systemd/system.conf.d
run install -m 0644 "$SRC/v168-watchdog.conf" /etc/systemd/system.conf.d/v168-watchdog.conf

echo "4. module autoload list"
if [ "$DRY" = 1 ]; then
	echo "  [dry] write /etc/modules-load.d/v168-power.conf"
	echo "  [dry] rm -f /etc/modules-load.d/v168-charger.conf"
else
	cat > /etc/modules-load.d/v168-power.conf <<'EOF'
# PORT(v168): external charger + PMIC battery monitor.
# The i2c client for the charger comes from the devicetree (charger@36), and
# the battery monitor is an MFD child of the MT6328, so loading the drivers is
# all it takes.  The battery driver defaults to read only AUXADC access
# (init_regs=0), which is what the hardware needs on this board.
ncp1854_charger
mt6328_battery
EOF
	rm -f /etc/modules-load.d/v168-charger.conf
fi

echo "5. kernel modules"
for ko in "$SRC"/*.ko; do
	[ -e "$ko" ] || continue
	echo "   $(basename "$ko")"
	run mkdir -p "$MODDIR"
	run install -m 0644 "$ko" "$MODDIR/$(basename "$ko")"
done
run depmod -a "$KREL" || true

echo "6. enable the guard"
run systemctl daemon-reload
run systemctl enable --now v168-battguard.service
echo "7. verification helper"
run install -m 0755 "$SRC/verify-power.sh" /usr/local/sbin/verify-power.sh


echo
echo "== state =="
systemctl is-active v168-battguard.service 2>/dev/null | sed 's/^/v168-battguard: /' || true
systemctl show -p RuntimeWatchdogUSec systemd 2>/dev/null || true
ls -l /dev/watchdog* 2>/dev/null || echo "/dev/watchdog: absent (check CONFIG_MEDIATEK_WATCHDOG and the mt6735-wdt node)"
echo "run verify-power.sh for the full check"
