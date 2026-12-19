#!/bin/sh
# PORT(v168): power/battery regression check.
#
# Run this after ANY change to the devicetree, the kernel, the i2c bus or the
# systemd unit set - in particular after adding the touch panel or the key
# drivers, which share the i2c bus and the PMIC with the charger and the
# battery monitor.  It answers one question: "is the power/battery side of the
# port still exactly as it was when it was accepted?"
#
#   usage: sh verify-power.sh          (root; on the phone)
#
# Exit status 0 = every check that must pass did pass.
set -u

PASS=0
FAIL=0
WARN=0

ok() {
	PASS=$((PASS + 1))
	echo "PASS  $*"
}

bad() {
	FAIL=$((FAIL + 1))
	echo "FAIL  $*"
}

warn() {
	WARN=$((WARN + 1))
	echo "warn  $*"
}

read_attr() {
	cat "/sys/class/power_supply/$1/$2" 2>/dev/null
}

echo "== v168 power/battery regression ($(date '+%F %T')) =="
echo "-- kernel"; uname -r

echo
echo "-- 1. supplies"
for s in battery ncp1854; do
	if [ -d "/sys/class/power_supply/$s" ]; then
		ok "power_supply $s present"
	else
		bad "power_supply $s MISSING"
	fi
done

echo
echo "-- 2. battery voltage"
uv=$(read_attr battery voltage_now)
case "${uv:-x}" in
''|*[!0-9]*)
	bad "battery voltage_now unreadable"
	;;
*)
	if [ "$uv" -ge 2500000 ] && [ "$uv" -le 4600000 ]; then
		ok "battery ${uv} uV ($((uv / 1000)) mV), capacity $(read_attr battery capacity)%"
	else
		bad "battery ${uv} uV outside the plausible 2.5 V .. 4.6 V window"
	fi
	;;
esac
[ "$(read_attr battery present)" = "1" ] && ok "battery present" || bad "battery not present"

echo
echo "-- 3. charger"
echo "   status=$(read_attr ncp1854 status) online=$(read_attr ncp1854 online) present=$(read_attr ncp1854 present)"
echo "   cv=$(read_attr ncp1854 constant_charge_voltage_max) uV charge=$(read_attr ncp1854 constant_charge_current_max) uA input=$(read_attr ncp1854 input_current_limit) uA"
echo "   battery online (PMIC CHRDET)=$(read_attr battery online)"
cv=$(read_attr ncp1854 constant_charge_voltage_max)
case "${cv:-x}" in
''|*[!0-9]*) bad "charger cv unreadable" ;;
*)
	if [ "$cv" -ge 3900000 ] && [ "$cv" -le 4350000 ]; then
		ok "charge voltage ${cv} uV inside the JEITA window (<= 4.34 V)"
	else
		bad "charge voltage ${cv} uV outside 3.9 V .. 4.35 V"
	fi
	;;
esac
if [ "$(read_attr ncp1854 online)" = "1" ] && [ "$(read_attr battery online)" = "1" ]; then
	ok "charger detected by both the NCP1854 and the PMIC CHRDET bit"
elif [ "$(read_attr ncp1854 online)" = "1" ] || [ "$(read_attr battery online)" = "1" ]; then
	warn "charger seen by only one of the two detectors (check the cable/host port)"
else
	warn "no charger detected (nothing plugged in, or the detect path broke)"
fi

echo
echo "-- 4. drivers and bus"
for m in ncp1854_charger mt6328_battery; do
	if lsmod 2>/dev/null | grep -q "^$m "; then
		ok "module $m loaded"
	else
		bad "module $m NOT loaded"
	fi
done
if [ -e /sys/bus/i2c/devices/0-0036 ]; then
	ok "i2c client 0-0036 (NCP1854) instantiated - devicetree node reached the driver"
else
	bad "i2c client 0-0036 missing (devicetree charger node broken?)"
fi
n=$(ls /sys/bus/i2c/devices/ | grep -c '^0-' || true)
echo "   $n i2c client(s) on bus 0: $(ls /sys/bus/i2c/devices/ | grep '^0-' | tr '\n' ' ')"
[ "$n" -ge 1 ] && ok "i2c bus 0 has clients" || bad "i2c bus 0 has no clients"

echo
echo "-- 5. watchdog"
if [ -e /dev/watchdog ]; then
	ok "/dev/watchdog present"
else
	bad "/dev/watchdog missing (CONFIG_MEDIATEK_WATCHDOG / mt6735-wdt node)"
fi
# NOTE: manager properties come from `systemctl show -p ...` with NO unit
# argument.  Asking for a unit called "systemd" returns nothing at all, which
# used to make this check pass for the wrong reason.
rws=$(systemctl show -p RuntimeWatchdogUSec 2>/dev/null | cut -d= -f2)
if [ -z "$rws" ] || [ "$rws" = "0" ] || [ "$rws" = "0s" ]; then
	if dmesg 2>/dev/null | grep -q "Watchdog running with a hardware timeout"; then
		ok "hardware watchdog armed by systemd (kernel log: $(dmesg | grep -o 'hardware timeout of [0-9]*s' | tail -1))"
	else
		bad "systemd is not feeding the hardware watchdog (RuntimeWatchdogUSec='${rws}')"
	fi
else
	ok "systemd runtime watchdog $rws, reboot watchdog $(systemctl show -p RebootWatchdogUSec 2>/dev/null | cut -d= -f2)"
fi

echo
echo "-- 6. units"
# R193: v168-adb2 / v168-usb-watch2 were retired in R183 and replaced by the
# single-owner pair below (see docs/35 + docs/36); the old names made this
# regression report two bogus FAILs.
for u in v168-battguard v168-gadget v168-usb-manager v168-console v168-devsnap v168-klog v168-wmt-launcher v168-wmt v168-bt; do
	st=$(systemctl is-active "$u" 2>/dev/null || true)
	case "$st" in
	active) ok "$u active" ;;
	*) bad "$u is '$st'" ;;
	esac
done
failed=$(systemctl list-units --state=failed --no-legend 2>/dev/null | wc -l)
[ "$failed" = "0" ] && ok "no failed units" || bad "$failed failed unit(s)"

echo
echo "-- 7. autoload configuration"
if [ -f /etc/modules-load.d/v168-power.conf ]; then
	ok "/etc/modules-load.d/v168-power.conf present"
	for m in ncp1854_charger mt6328_battery; do
		if grep -q "^$m\$" /etc/modules-load.d/v168-power.conf; then
			ok "$m listed for autoload"
		else
			bad "$m missing from the autoload list"
		fi
	done
else
	bad "/etc/modules-load.d/v168-power.conf missing"
fi
[ -f /etc/modules-load.d/v168-charger.conf ] && warn "old v168-charger.conf still present (duplicate autoload)" || true

echo
echo "== $PASS passed, $FAIL failed, $WARN warning(s) =="
[ "$FAIL" = "0" ] || exit 1
exit 0
