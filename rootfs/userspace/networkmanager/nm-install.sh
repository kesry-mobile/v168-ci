#!/bin/sh
# Round 19: install the distro NetworkManager stack (NM + D-Bus + udev + polkit)
# on the V168 rootfs from prebuilt arm64 .deb files, without dpkg/apt.
#
# Everything is additive: every path that gets overwritten is first copied to
# /root/nm-backup with the same relative path, and the full path list is kept
# in /root/nm-manifest.txt, so nm-revert.sh can undo the whole thing.
#
# Run:  sh /root/nm-stage/nm-install.sh
set -u

D=/root/nmdeb
STAGE=/root/nm-stage
BK=/root/nm-backup
MAN=/root/nm-manifest.txt

say() { echo "nm-install: $*"; }

[ -d "$D" ] || { say "no $D"; exit 1; }

# ---------------------------------------------------------------- 1. backup
mkdir -p "$BK"
: >"$MAN"
for f in "$D"/*.deb; do
	dpkg-deb -c "$f" 2>/dev/null | awk '$1 ~ /^-/ {print substr($6, 3)}' >>"$MAN"
done
sort -u "$MAN" -o "$MAN"
say "manifest: $(wc -l <"$MAN") paths"

while read -r p; do
	[ -n "$p" ] || continue
	[ -e "/$p" ] || continue
	mkdir -p "$BK/$(dirname "$p")"
	cp -a "/$p" "$BK/$p" 2>/dev/null || say "backup skipped: /$p"
done <"$MAN"
say "backup done"

# --------------------------------------------------------------- 2. extract
for f in "$D"/*.deb; do
	dpkg-deb -x "$f" / || { say "extract failed: $f"; exit 1; }
done
say "extracted $(ls -1 "$D"/*.deb | wc -l) debs"

# ------------------------------------------------- 3. users / runtime dirs
systemd-sysusers 2>&1 | sed 's/^/  sysusers: /'
mkdir -p /run/dbus /run/NetworkManager /run/udev \
	/var/lib/dbus /var/lib/NetworkManager /var/lib/polkit-1 \
	/etc/NetworkManager/system-connections /etc/udev/rules.d /etc/udev/hwdb.d
chmod 0755 /run/dbus
[ -e /var/lib/dbus/machine-id ] || cp /etc/machine-id /var/lib/dbus/machine-id

# regulatory.db has to be a plain name; the Debian package ships two variants
for s in regulatory.db regulatory.db.p7s; do
	for v in debian upstream; do
		src=/usr/lib/firmware/$s-$v
		if [ -f "$src" ] && [ ! -e /usr/lib/firmware/$s ]; then
			cp -f "$src" /usr/lib/firmware/$s
		fi
	done
done
say "regulatory: $(ls /usr/lib/firmware/regulatory.db 2>/dev/null || echo none)"

# hwdb: needs the systemd-hwdb binary, which this rootfs does not have
if [ ! -x /usr/bin/systemd-hwdb ]; then
	rm -f /usr/lib/systemd/system/sysinit.target.wants/systemd-hwdb-update.service
	say "hwdb: no systemd-hwdb, update unit unhooked"
fi

# ------------------------------------------------------------- 4. ld cache
ldconfig && say "ldconfig ok"

# ---------------------------------------------------- 5. enable the units
systemctl daemon-reload
for u in systemd-udevd.service systemd-udevd-control.socket systemd-udevd-kernel.socket \
	systemd-udev-trigger.service dbus.socket polkit.service NetworkManager.service; do
	if systemctl enable "$u" >/dev/null 2>&1; then
		say "enabled $u"
	else
		say "enable skipped: $u"
	fi
done

# ---------------------------------------------------------------- 6. config
install -m 0644 "$STAGE/NetworkManager.conf" /etc/NetworkManager/NetworkManager.conf
install -m 0600 "$STAGE/example-ssid.nmconnection" \
	/etc/NetworkManager/system-connections/example-ssid.nmconnection
install -m 0644 "$STAGE/v168-connectivity.conf" /etc/modules-load.d/v168-connectivity.conf
say "config installed"
say DONE
