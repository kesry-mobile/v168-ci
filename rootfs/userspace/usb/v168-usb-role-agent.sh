#!/bin/sh
# V168 USB role agent -- OTG host <-> gadget handover, gadget controlled ONLY by gc.
#
# Rules (user requirement):
#   * inserting an OTG adapter (ID grounded -> role "host")  : release the gadget  (gc -d)
#   * removing  it / plugging a data or charge cable         : enable the gadget   (gc -e)
#   * pure charging must not be disturbed: a charger leaves the role at "device",
#     the gadget is already up, so nothing is touched at all.
#
# The gadget is never manipulated through configfs here - only through gc(1), the
# vendor's own tool and the only owner of the gadget.  The vendor services
# v168-usb-watch2 and v168-adb2 both re-create the gadget when it disappears
# (watch2 treats a deactivated gadget as a cable pull), so they are stopped
# *before* gc -d and started again after gc -e.
#
# ROUND 99 HARDENING -- this agent must never be able to fight itself or watch2:
#   * a role has to be stable for SETTLE seconds before it is acted on, so a bouncing
#     ID pin / glitchy role switch cannot produce gadget churn;
#   * at most one gadget action per COOLDOWN seconds;
#   * the device branch starts the units FIRST and only falls back to gc -e after a
#     grace period, because v168-adb2 does the full gadget bring-up itself;
#   * units are only ever `start`ed, never `restart`ed (start is a no-op when active),
#     so the agent can not restart v168-adb2 in a loop;
#   * while the maintenance lock /run/v168-usb-hold exists the agent does nothing;
#   * every attempt is logged, including why nothing was done.

ROLE=/sys/class/usb_role/11200000.usb-role-switch/role
GC=/usr/local/sbin/gc
LOG=/mnt/userdata/v168-usb-role-agent.log
HOLD=/run/v168-usb-hold	# maintenance lock: while it exists the agent does nothing
POLL=0.2
SETTLE=2		# a role has to be stable this many seconds
COOLDOWN=30		# minimum seconds between two gadget actions
UNITS="v168-usb-watch2.service v168-adb2.service"

log() { echo "$(date +%H:%M:%S) $*" >>"$LOG"; }

now() { date +%s; }

gadget_up() {
	$GC -l 2>/dev/null | grep -q 'UDC[[:space:]]*musb-hdrc'
}

# wait_gadget <seconds> -- give v168-adb2 its own bring-up window first
wait_gadget() {
	i=0
	while [ $i -lt "$1" ]; do
		gadget_up && return 0
		sleep 1
		i=$((i + 1))
	done
	return 1
}

act_host() {
	log "role=host -> releasing the gadget for OTG host mode"
	# both units resurrect the gadget; stop them first (gc stays the owner)
	systemctl stop $UNITS 2>/dev/null
	sleep 1
	$GC -d >/dev/null 2>&1
	if gadget_up; then
		log "  WARN: gadget still up after gc -d"
	else
		log "  gadget released (gc -d)"
	fi
	last_act=$(now)
}

act_device() {
	# v168-adb2 owns the full bring-up; start it (idempotent) and give it time
	systemctl start $UNITS 2>/dev/null
	if wait_gadget 10; then
		log "role=device -> gadget up (units started, gc not touched)"
		last_act=$(now)
		return
	fi
	log "role=device -> units did not bring the gadget up, falling back to gc -e"
	$GC -e >/dev/null 2>&1
	if gadget_up; then
		log "  gadget enabled (gc -e)"
	else
		log "  WARN: gc -e did not bring the gadget up; not retrying (cooldown)"
	fi
	last_act=$(now)
}

log "start (pid $$)"
last=""
cand=""
cand_since=0
last_act=$(( $(now) - COOLDOWN ))

while :; do
	r=$(cat "$ROLE" 2>/dev/null)
	t=$(now)

	if [ -e "$HOLD" ]; then
		# maintenance lock: a human owns the gadget right now
		last="$r"
		sleep $POLL
		continue
	fi

	# --- role debounce: accept a new role only after it has been stable for SETTLE s
	if [ "$r" != "$cand" ]; then
		cand="$r"
		cand_since=$t
	fi

	if [ "$r" = "$last" ] || [ $((t - cand_since)) -lt $SETTLE ]; then
		sleep $POLL
		continue
	fi

	last="$r"

	case "$r" in
	host)
		if [ $((t - last_act)) -lt $COOLDOWN ]; then
			log "role=host -> change ignored (cooldown $((t - last_act))s < ${COOLDOWN}s)"
		else
			act_host
		fi
		;;
	device)
		if gadget_up; then
			# charger or data cable while the gadget is already there
			log "role=device -> gadget already up, nothing to do"
		elif [ $((t - last_act)) -lt $COOLDOWN ]; then
			log "role=device -> change ignored (cooldown $((t - last_act))s < ${COOLDOWN}s)"
		else
			act_device
		fi
		;;
	*)
		# cable removed: leave the gadget exactly as it is
		log "role=${r:-<none>} -> no action"
		;;
	esac

	sleep $POLL
done
