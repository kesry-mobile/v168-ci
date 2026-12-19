#!/bin/sh
# Install the V168 USB role agent AND the hardened gadget watchdog on the phone.
# Run as root on the device:
#     sh install-usb-role-agent.sh [--uninstall]
#
# Round 99: both restart sources live in this one installer because they have to be
# deployed together -- the role agent calls `systemctl stop` on the watchdog before
# gc -d, and the watchdog must know about the /run/v168-usb-hold maintenance lock.
# Deploying only one of them re-opens the self-triggering loop that made the Windows
# host abandon the composite device.
set -e

HERE=$(dirname "$0")
DEST_AGENT=/usr/local/sbin/v168-usb-role-agent.sh
DEST_AGENT_UNIT=/etc/systemd/system/v168-usb-role-agent.service
DEST_WATCH=/usr/local/sbin/v168-usb-watch2
HOLD=/run/v168-usb-hold

if [ "$1" = "--uninstall" ]; then
	systemctl disable --now v168-usb-role-agent.service 2>/dev/null || true
	rm -f "$DEST_AGENT_UNIT" "$DEST_AGENT"
	systemctl daemon-reload
	echo "uninstalled the role agent (watch2 left in place)"
	exit 0
fi

# the agent only ever calls gc(1) - refuse to install without it
if [ ! -x /usr/local/sbin/gc ]; then
	echo "ERROR: /usr/local/sbin/gc not found (the gadget owner must stay gc)" >&2
	exit 1
fi
if [ ! -e /sys/class/usb_role/11200000.usb-role-switch/role ]; then
	echo "ERROR: usb role switch missing - does the DT have 'usb-role-switch;'?" >&2
	exit 1
fi

# never install a script that does not even parse
sh -n "$HERE/v168-usb-role-agent.sh"
sh -n "$HERE/v168-usb-watch2"

# --- role agent ------------------------------------------------------------
cp "$HERE/v168-usb-role-agent.sh" "$DEST_AGENT" && chmod 0755 "$DEST_AGENT"
cp "$HERE/v168-usb-role-agent.service" "$DEST_AGENT_UNIT" && chmod 0644 "$DEST_AGENT_UNIT"

# --- watchdog --------------------------------------------------------------
# keep the previously deployed script so the change is reversible on the device
if [ -f "$DEST_WATCH" ] && [ ! -f "$DEST_WATCH.bak-round99" ]; then
	cp -p "$DEST_WATCH" "$DEST_WATCH.bak-round99"
	echo "backed up the old watchdog to $DEST_WATCH.bak-round99"
fi
cp "$HERE/v168-usb-watch2" "$DEST_WATCH" && chmod 0755 "$DEST_WATCH"

systemctl daemon-reload
systemctl restart v168-usb-watch2.service 2>/dev/null || true
systemctl enable --now v168-usb-role-agent.service
sleep 1
systemctl --no-pager --lines=0 status v168-usb-role-agent.service || true
systemctl --no-pager --lines=0 status v168-usb-watch2.service || true
echo "installed; logs: /mnt/userdata/v168-usb-role-agent.log /mnt/userdata/v168-usb-watch2.log"
echo "maintenance lock: touch $HOLD  (disables the watchdog while you use gc)"
