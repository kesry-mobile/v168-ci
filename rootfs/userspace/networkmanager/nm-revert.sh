#!/bin/sh
# Undo the Round 19 NetworkManager stack installation: remove every file the
# debs added and restore the backed-up originals.
#
# Run:  sh /root/nm-stage/nm-revert.sh
set -u

BK=/root/nm-backup
MAN=/root/nm-manifest.txt

say() { echo "nm-revert: $*"; }

systemctl disable --now NetworkManager.service polkit.service dbus.socket \
	systemd-udev-trigger.service systemd-udevd.service \
	systemd-udevd-control.socket systemd-udevd-kernel.socket >/dev/null 2>&1

while read -r p; do
	[ -n "$p" ] || continue
	if [ -e "$BK/$p" ]; then
		mkdir -p "$(dirname "/$p")"
		cp -a "$BK/$p" "/$p"
	else
		rm -f "/$p"
	fi
done <"$MAN"
say "restored $(wc -l <"$MAN") paths"

# symlinks the installer created
for u in systemd-udevd.service systemd-udevd-control.socket systemd-udevd-kernel.socket \
	systemd-udev-trigger.service dbus.socket polkit.service NetworkManager.service; do
	find /etc/systemd/system -name "$u" -delete 2>/dev/null
done

rm -f /etc/NetworkManager/NetworkManager.conf \
	/etc/NetworkManager/system-connections/example-ssid.nmconnection \
	/etc/modules-load.d/v168-connectivity.conf
ldconfig
systemctl daemon-reload
say DONE
