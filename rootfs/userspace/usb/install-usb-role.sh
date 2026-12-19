#!/bin/sh
# install-usb-role.sh -- install the gadget/role gate on the device.
#
# Run it from the directory that holds the three files (scp them to /tmp first):
#
#     scp userspace/usb/v168-usb-role.{sh,service} \
#         userspace/usb/89-v168-usb-role.rules userspace/usb/install-usb-role.sh \
#         root@phone:/tmp/
#     ssh root@phone 'sh /tmp/install-usb-role.sh'
#
# After this the gadget is no longer a boot target: v168-usb-role starts it when
# the port is a device and stops it when an OTG adapter turns the port into a
# host (binding a gadget in host mode wedges this board).
set -eu

here=$(dirname "$0")

install -m 0755 "$here/v168-usb-role.sh"      /usr/local/sbin/v168-usb-role.sh
install -m 0644 "$here/v168-usb-role.service" /etc/systemd/system/v168-usb-role.service
install -m 0644 "$here/89-v168-usb-role.rules" /etc/udev/rules.d/89-v168-usb-role.rules

systemctl daemon-reload
udevadm control --reload-rules || true

# The role gate owns them now, so they must not start on their own at boot.
systemctl disable v168-adb2.service v168-usb-watch2.service 2>/dev/null || true

systemctl enable v168-usb-role.service
systemctl restart v168-usb-role.service || true

echo "--- v168-usb-role status ---"
systemctl --no-pager --lines=5 status v168-usb-role.service || true
echo "--- gadget units ---"
for u in v168-adb2 v168-usb-watch2; do
	printf '%-18s enabled=%s active=%s\n' "$u" \
		"$(systemctl is-enabled "$u.service" 2>/dev/null || echo no)" \
		"$(systemctl is-active "$u.service" 2>/dev/null || echo no)"
done
echo "--- connector online ---"
for f in /sys/class/power_supply/usb-charger-*/online; do
	[ -e "$f" ] && echo "$f = $(cat "$f")"
done

echo "STATE=usb-role-installed"
