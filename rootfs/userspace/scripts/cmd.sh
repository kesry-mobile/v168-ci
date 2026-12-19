#!/bin/sh
# v5 -> v6: order fixed.  The console must start *after* the gadget is built,
# and must not be running while it is rebuilt: an open /dev/ttyGS0 makes the
# unbind fail and the phone loses USB entirely (that is how the v5 run over the
# serial console killed our own channel).  Also: no auto-reboot of any kind is
# left behind - the old 300 s one and the 20 min v168-reboot.timer both used to
# throw a live debug session back into Android.
#
# One USB bring-up per boot.  The initramfs no longer enables v168-adb or the
# watchdog, and it deletes leftover enable links, so this script is the only
# thing that starts adbd.
U=/mnt/userdata/local/tmp
L=/var/log/v168-live.log
mkdir -p $U 2>/dev/null
: > $L
exec >> $L 2>&1
# v7: keep the fb console quiet (every console line costs a slow scroll and
# serialises the whole bring-up) and log where a reset cannot destroy it:
# the rootfs, Android's data partition and 10 MiB into the cache partition
# (Android's own last_kmsg overwrites offset 0 on every boot).
say() { echo "$*"; echo "$*" >> $U/v168-live.log 2>/dev/null; }
con() { echo "$*" > /dev/console 2>/dev/null; }

say "=== v168 live driver v6 $(date -u 2>/dev/null) ==="

# --- no automatic reboot back to Android, ever ----------------------------
pkill -f "sleep 300" 2>/dev/null || true
systemctl stop v168-reboot.timer 2>/dev/null || true
systemctl disable v168-reboot.timer 2>/dev/null || true
mkdir -p /root/v168-disabled 2>/dev/null
mv -f /etc/systemd/system/v168-reboot.timer /root/v168-disabled/ 2>/dev/null || true
mv -f /etc/systemd/system/v168-reboot.service /root/v168-disabled/ 2>/dev/null || true
rm -f /etc/systemd/system/timers.target.wants/v168-reboot.timer 2>/dev/null || true
systemctl daemon-reload 2>/dev/null || true
say "reboot timer: enabled=[$(systemctl is-enabled v168-reboot.timer 2>&1)] active=[$(systemctl is-active v168-reboot.timer 2>&1)] sleep300=[$(pgrep -f 'sleep 300' | tr '\n' ' ')]"

systemctl mask v168-adb.service v168-usb-watch.service serial-getty@ttyGS0.service 2>/dev/null || true
systemctl stop v168-adb.service v168-usb-watch.service 2>/dev/null || true
kill -9 $(pidof adbd) 2>/dev/null || true
sleep 1
say "boot-image usb units masked; adbd=[$(pidof adbd 2>/dev/null || echo none)]"

for f in v168-adb2 v168-usb-watch2 v168-console; do
	if [ -f $U/$f ]; then
		cp $U/$f /usr/local/sbin/$f && chmod 755 /usr/local/sbin/$f
		say "installed $f"
	else
		say "MISSING $U/$f"
	fi
done
for f in v168-adb2.service v168-usb-watch2.service v168-console.service; do
	[ -f $U/$f ] && cp $U/$f /etc/systemd/system/$f && say "installed $f"
done
systemctl daemon-reload 2>/dev/null || true

# The serial console must not hold the ACM tty while the gadget is rebuilt.
systemctl stop v168-console.service 2>/dev/null || true

dmesg -w > $U/v168-dmesg.log 2>&1 &
say "dmesg capture started"

# Start, do not enable.  An enabled unit races this script on the next boot.
say "--- systemctl start v168-adb2.service ---"
systemctl start v168-adb2.service
say "v168-adb2: $(systemctl is-active v168-adb2.service 2>&1)"

systemctl start v168-usb-watch2.service 2>/dev/null || true
say "watchdog2: $(systemctl is-active v168-usb-watch2.service 2>&1)"

# Only now: /dev/ttyGS0 exists again (v168-console waits for it in a loop).
systemctl enable v168-console.service 2>/dev/null || true
systemctl start v168-console.service 2>/dev/null || true
say "console: $(systemctl is-active v168-console.service 2>&1)"

say "udc=[$(cat /sys/class/udc/*/state 2>&1 | head -1)] adbd=[$(pidof adbd 2>/dev/null || echo none)]"
tail -n 12 /var/log/v168-adb2.log >> $L 2>/dev/null || true
cp $L $U/v168-live.log 2>/dev/null
chmod 666 $U/v168-live.log 2>/dev/null
{ echo "###V168-LIVE $(date 2>/dev/null)"; cat $L; echo "###V168-LIVE-END"; } > /tmp/v168-live.dump 2>/dev/null
[ -b /dev/mmcblk0p20 ] && dd if=/tmp/v168-live.dump of=/dev/mmcblk0p20 bs=4096 seek=2560 conv=notrunc 2>/dev/null
con "v168: live driver done, usb=[$(cat /sys/class/udc/*/state 2>&1 | head -1)] log=/data/local/tmp/v168-live.log"
# agent renames this script to .done after it returns; keep a copy
cp /mnt/userdata/local/tmp/v168-cmd.sh /mnt/userdata/local/tmp/v168-cmd.keep 2>/dev/null
sync
say "=== v168 live driver v6 done ==="
