#!/bin/sh
# V168 Bluetooth bring-up.
#
# The MT6625 BT core is reached through the same WMT/STP stack as WiFi:
#   - mtk_stp_bt_soc.ko registers an *in-kernel* HCI device (hci0) plus
#     /dev/stpbt; it needs bluetooth.ko (BT core) and ecdh_generic.ko.
#   - The actual chip power-on happens in hdev->open(), i.e. when userspace
#     brings hci0 up (HCIDEVUP) - that is where mtk_wcn_wmt_func_on(BT) runs.
#
# ORDERING MATTERS: the WMT power-on path is shared with WiFi and the firmware
# patch handshake must complete first (see v168-wmt-up.sh / docs 02 C-6), so
# this unit runs After=v168-wmt.service.  Do NOT move these modules into
# modules-load.d: loading them at sysinit would let bluetoothd power the chip
# on before the WiFi patch has been served.
set -u

LOG=/var/log/v168-bt.log
MODULES="ecc ecdh_generic bluetooth mtk_stp_bt_soc"
HCICONFIG=/usr/bin/hciconfig

exec >>"$LOG" 2>&1
echo "=== v168-bt-up $(date -u 2>/dev/null) ==="

say() { echo "$@"; echo "$@" >/dev/console 2>/dev/null || true; }

for m in $MODULES; do
	if ! grep -q "^$m " /proc/modules; then
		modprobe "$m" && say "v168-bt: modprobe $m"
	fi
done

i=0
while [ ! -e /sys/class/bluetooth/hci0 ] && [ $i -lt 30 ]; do i=$((i + 1)); sleep 1; done
if [ ! -e /sys/class/bluetooth/hci0 ]; then
	say "v168-bt: no hci0 after 30s"
	exit 1
fi
say "v168-bt: hci0 present (after ${i}s)"

[ -x "$HCICONFIG" ] || { say "v168-bt: no $HCICONFIG (bluez missing)"; exit 0; }

# already up? (hciconfig prints "UP RUNNING")
if "$HCICONFIG" hci0 2>/dev/null | grep -q "UP RUNNING"; then
	say "v168-bt: hci0 already up"
else
	"$HCICONFIG" hci0 up || { say "v168-bt: hciconfig up failed"; exit 1; }
	sleep 2
	say "v168-bt: hci0 up"
fi

"$HCICONFIG" hci0 2>&1 | sed 's/^/v168-bt: /'
