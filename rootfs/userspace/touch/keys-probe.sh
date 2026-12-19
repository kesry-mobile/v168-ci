#!/bin/sh
# v168-keys-probe: deliberately load the MT6328 PMIC key driver on a live
# system, writing down everything, so that a hang can be diagnosed afterwards.
#
# Run it in the background and poll the log:
#   nohup sh /root/keys-probe.sh >/dev/null 2>&1 &
#   tail -f /var/log/v168-keys-probe.log
# If the machine hangs, the last lines of this log, plus
# /data/v168-trail-debian-prev.txt (from Android) are the evidence.
#
# Nothing here is built into the kernel or auto-loaded, so a hang cannot turn
# into a boot loop - the next boot simply comes up without the key driver.
set -u
L=/var/log/v168-keys-probe.log
R=/sys/kernel/debug/regmap/10001000.pwrap/registers
CTL=/sys/kernel/debug/dynamic_debug/control
MOD=/lib/modules/7.0.10/mtk-pmic-keys.ko

say() { echo "=== uptime=$(cut -d' ' -f1 /proc/uptime) $*" >> $L 2>/dev/null; sync; }

regs() {
	for a in 0220 02a0 02ac 02b2 02b8 02be 02c4 02c6 02c8; do
		grep -a -m1 "^$a:" $R 2>/dev/null
	done
}

dump_state() {
	echo "--- interrupts (mt-eint 206 pmic / 10 touch) ---" >> $L
	grep -a -E "mt-eint +(206|10) " /proc/interrupts >> $L 2>/dev/null
	echo "--- pmic regs (TOPSTATUS/TOP_RST_MISC/INT_CON0-2/INT_MISC_CON/INT_STATUS0-2) ---" >> $L
	regs >> $L
	echo "--- lsmod (mtk) ---" >> $L
	lsmod 2>/dev/null | grep -i mtk >> $L 2>/dev/null
	echo "--- input devices ---" >> $L
	grep -a -E "^N:|^H:" /proc/bus/input/devices >> $L 2>/dev/null
	ls -l /dev/input/ >> $L 2>&1
}

: > $L
say "phase=0 start"
[ -f "$MOD" ] || { say "ABORT: $MOD missing"; exit 1; }
dump_state

say "phase=1 enable dynamic debug for the built-in PMIC IRQ core"
echo "file drivers/mfd/mt6397-irq.c +p" > $CTL 2>>$L
echo "dyndbg hits: $(grep -c 'mt6397-irq.c' $CTL 2>/dev/null)" >> $L

# A live kernel log that keeps growing next to our own lines: the crash trail
# syncs the filesystem every 2 s, so this survives a hard hang.
( dmesg --follow >> $L 2>/dev/null ) &

say "phase=2 insmod $MOD dyndbg=+p"
insmod $MOD dyndbg=+p >> $L 2>&1
rc=$?
say "phase=3 insmod returned rc=$rc (log ending at phase=2 means the machine hung)"

sleep 5
say "phase=4 5 s after insmod"
sleep 5
say "phase=5 10 s after insmod"
dump_state
say "phase=6 done"
