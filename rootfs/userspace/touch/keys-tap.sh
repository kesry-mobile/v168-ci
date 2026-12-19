#!/bin/sh
# Watch the PMIC power key: interrupt counter + input events.
#
# The event node is found by input device *name*, not by number: with the
# driver built in it probes at ~1 s and ends up as event0, while a module
# load after the touchscreen makes it event1.
#
#   nohup sh /root/keys-tap.sh >/dev/null 2>&1 &
#   cat /var/log/v168-keys-irq.log      (mt-eint 206 count over time)
#   cat /var/log/v168-keys-tap.log      (KEY_POWER press/release)
set -u
L=/var/log/v168-keys-tap.log
I=/var/log/v168-keys-irq.log
: > $L; : > $I

DEV=""
for d in /sys/class/input/event*; do
	[ -r "$d/device/name" ] || continue
	if [ "$(cat "$d/device/name" 2>/dev/null)" = "mtk-pmic-keys" ]; then
		DEV=/dev/input/$(basename "$d")
		break
	fi
done
if [ -z "$DEV" ]; then
	echo "keys-tap: no input device named mtk-pmic-keys" >> $L
	exit 1
fi
echo "keys-tap: watching $DEV" >> $L

(
	while :; do
		echo "$(cut -d' ' -f1 /proc/uptime) $(grep -a 'mt-eint 206' /proc/interrupts)" >> $I
		sleep 2
	done
) &

timeout 900 evtest "$DEV" >> $L 2>&1
