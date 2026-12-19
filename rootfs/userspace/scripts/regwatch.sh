#!/bin/sh
# v168 regwatch: sample CONNSYS/BTIF/SPM/EMI-MPU registers during a WMT bring-up.
# usage: regwatch.sh [outfile] [seconds]
OUT=${1:-/var/log/v168-regwatch.txt}
SECS=${2:-45}
BB=/usr/bin/busybox
[ -x $BB ] || BB=busybox
: > "$OUT"

rd() { printf "%s %s\n" "$1" "$($BB devmem $1 2>/dev/null)"; }

# one-shot: full EMI MPU window + topckgen mux registers
{
	echo "=== static dump t=$(cut -d' ' -f1 /proc/uptime) ==="
	i=0
	while [ $i -lt 40 ]; do
		rd $(printf "0x%08x" $((0x10203160 + i * 8)))
		i=$((i + 1))
	done
	echo "--- emi ctrl"
	i=0
	while [ $i -lt 24 ]; do
		rd $(printf "0x%08x" $((0x10203000 + i * 4)))
		i=$((i + 1))
	done
	echo "--- topckgen mux/cfg"
	for a in 0x10000000 0x10000040 0x10000044 0x10000048 0x10000080 0x10000084 0x10000088 0x10000320 0x10001000 0x10001220 0x10001228 0x10001000 0x10006000; do
		rd $a
	done
	echo "--- consys/ap_rgu"
	for a in 0x18070000 0x18070004 0x18070008 0x1807000c 0x18070110 0x10212000 0x10212018; do
		rd $a
	done
} >> "$OUT"

end=$(( $(date +%s) + SECS ))
while [ "$(date +%s)" -lt "$end" ]; do
	{
		printf "=== t=%s ===\n" "$(cut -d' ' -f1 /proc/uptime)"
		for a in 0x1100C000 0x1100C004 0x1100C008 0x1100C014 0x1100C048 \
			0x1100C04C 0x1100C054 0x1100C060 0x1100C064 0x1100C068 0x1100C06C; do
			rd $a
		done
		for a in 0x10006000 0x10006280 0x1000660C 0x10006610 \
			0x18070000 0x18070008 0x18070110; do
			rd $a
		done
	} >> "$OUT"
	sleep 1
done
sync
echo "regwatch done -> $OUT"
