#!/bin/sh
# V168 USB role agent v2 (R178) -- state reconciler, not an edge detector.
#
# Rules that must never change:
#   * the gadget is owned by gc(1) only; this agent just stops/starts the two
#     systemd units and calls gc -d when the port has to become a host;
#   * inserting an OTG adapter (ID grounded -> role "host") releases the gadget;
#     removing it / plugging a data or charge cable brings the gadget back;
#   * pure charging must not be disturbed (role stays "device", gadget already
#     up => nothing happens);
#   * while /run/v168-usb-hold exists the agent does nothing (human at work);
#   * units are only ever `start`ed, never `restart`ed.
#
# Why v2 (R177/R178): v1 was edge-triggered with a 30 s COOLDOWN.  A quick
# "adapter out -> data cable in" swap produced role=host at t0 and role=device
# at t0+16 s, and the device action was swallowed:
#
#   06:52:42 role=host -> releasing the gadget
#   06:52:43   gadget released (gc -d)
#   06:52:59 role=device -> change ignored (cooldown 16s < 30s)   <-- gadget
#                                                                   never came back
#
# The kernel side had already re-armed the controller, so the phone sat with
# adb2 inactive, udc "not attached", no adb/rndis and no charging path.  v2
# therefore converges on the *desired state* every few seconds instead of
# acting once per edge:
#
#   desired host   -> gadget must be DOWN   (stop units + gc -d, retried)
#   desired device -> gadget must be UP     (start units, retried; adb2 owns
#                                            the actual bring-up, this agent
#                                            never calls gc -e)
#   role none      -> leave everything alone
#
# The 2 s settle stays: it keeps a bouncing ID pin from doing anything.

ROLE=/sys/class/usb_role/11200000.usb-role-switch/role
GC=/usr/local/sbin/gc
LOG=/mnt/userdata/v168-usb-role-agent.log
HOLD=/run/v168-usb-hold
POLL=0.2
SETTLE=2		# a role has to be stable this many seconds
HOST_RETRY=5		# while role=host and the gadget is still up
DEVICE_RETRY=10		# while role=device and the gadget is still down
UNITS="v168-usb-watch2.service v168-adb2.service"

log() { echo "$(date +%H:%M:%S) $*" >>"$LOG"; }
now() { date +%s; }

# bound to a UDC == the gadget is up.  Read the configfs file directly instead
# of parsing gc output: the tool prints a stale description after a failed run.
gadget_up() {
	for f in /sys/kernel/config/usb_gadget/*/UDC; do
		[ -r "$f" ] || continue
		[ -n "$(cat "$f" 2>/dev/null)" ] && return 0
	done
	return 1
}

wait_gadget() {
	i=0
	while [ $i -lt "$1" ]; do
		gadget_up && return 0
		sleep 1
		i=$((i + 1))
	done
	return 1
}

release_gadget() {
	log "role=host -> releasing the gadget for OTG host mode"
	systemctl stop $UNITS 2>/dev/null
	sleep 1
	$GC -d >/dev/null 2>&1
	if gadget_up; then
		log "  WARN: gadget still up after gc -d (retry in ${HOST_RETRY}s)"
	else
		log "  gadget released (gc -d)"
	fi
}

bring_up_gadget() {
	log "role=device -> starting the gadget units"
	systemctl start $UNITS 2>/dev/null
	if wait_gadget 10; then
		log "  gadget up (units started, gc not touched)"
		return 0
	fi
	log "  WARN: gadget still down; adb2 keeps retrying by itself"
	return 1
}

log "start v2 (pid $$)"
want=""
cand=""
cand_since=0
last_host_try=0
last_dev_try=0

while :; do
	r=$(cat "$ROLE" 2>/dev/null)
	t=$(now)

	if [ -e "$HOLD" ]; then
		# maintenance lock: a human owns the gadget right now
		sleep $POLL
		continue
	fi

	# --- role debounce: accept a new role only after SETTLE seconds
	if [ "$r" != "$cand" ]; then
		cand="$r"
		cand_since=$t
	fi
	if [ $((t - cand_since)) -lt $SETTLE ]; then
		sleep $POLL
		continue
	fi

	case "$r" in
	host)
		if [ "$want" != "host" ]; then
			want="host"
			log "role=host (stable) -> want gadget DOWN"
		fi
		if gadget_up && [ $((t - last_host_try)) -ge $HOST_RETRY ]; then
			last_host_try=$t
			release_gadget
		fi
		;;
	device)
		if [ "$want" != "device" ]; then
			want="device"
			log "role=device (stable) -> want gadget UP"
		fi
		if ! gadget_up && [ $((t - last_dev_try)) -ge $DEVICE_RETRY ]; then
			last_dev_try=$t
			bring_up_gadget
		fi
		;;
	*)
		if [ "$want" != "none" ]; then
			want="none"
			log "role=${r:-<none>} -> no action"
		fi
		;;
	esac

	sleep $POLL
done
