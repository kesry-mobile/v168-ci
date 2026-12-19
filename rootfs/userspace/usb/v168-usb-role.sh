#!/bin/sh
# v168-usb-role -- keep the USB gadget in sync with the micro-USB connector role.
#
# The connector driver (usb-conn-gpio) derives its power_supply ONLINE property
# straight from the role it just programmed:
#
#     ONLINE == 1   <=>  role DEVICE   (a host, i.e. a PC, is on the other end)
#     ONLINE == 0   <=>  role HOST or NONE (OTG adapter inserted, or nothing)
#
# so /sys/class/power_supply/usb-charger-*/online is the authoritative signal,
# and it is reliable even though /sys/class/usb_role/*/role is not (it reports
# "none" on this glue).
#
# Why it matters: binding a configfs gadget while musb is already in HOST mode
# wedges this board -- the kernel logs
#
#     configfs-gadget.g1 gadget.0: HOST MAC ...
#
# and the phone hard-resets ~90 s later.  v168-adb2 / v168-usb-watch2 restart
# the gadget on their own, so the role has to gate them automatically instead
# of relying on someone remembering `systemctl stop`.
#
# Idempotent: safe to run on every uevent, on boot, and by hand.

set -u
PATH=/usr/sbin:/usr/bin:/sbin:/bin

log() { echo "v168-usb-role: $*"; }

online=""
for f in /sys/class/power_supply/usb-charger-*/online; do
	[ -e "$f" ] || continue
	online=$(cat "$f" 2>/dev/null) || online=""
	break
done

if [ -z "$online" ]; then
	# No connector power supply at all (module not loaded yet, or the DT has
	# no connector): never leave a gadget bound blind.
	if systemctl is-active --quiet v168-adb2.service ||
	   systemctl is-active --quiet v168-usb-watch2.service; then
		log "no usb-charger device: stopping the gadget"
		systemctl stop v168-usb-watch2.service 2>/dev/null || true
		systemctl stop v168-adb2.service 2>/dev/null || true
	fi
	exit 0
fi

if [ "$online" = "1" ]; then
	if systemctl is-active --quiet v168-adb2.service; then
		log "online=1 (role device): gadget already running"
		exit 0
	fi
	log "online=1 (role device): starting the gadget"
	systemctl start v168-adb2.service 2>/dev/null || true
	systemctl start v168-usb-watch2.service 2>/dev/null || true
else
	if systemctl is-active --quiet v168-adb2.service ||
	   systemctl is-active --quiet v168-usb-watch2.service; then
		log "online=0 (role host/none): stopping the gadget"
		systemctl stop v168-usb-watch2.service 2>/dev/null || true
		systemctl stop v168-adb2.service 2>/dev/null || true
	fi
fi

exit 0
