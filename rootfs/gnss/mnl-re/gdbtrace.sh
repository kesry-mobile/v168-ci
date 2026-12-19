#!/bin/sh
# gdbtrace.sh -- run mnld-lite-fake under qemu's gdbstub and watch the GNSS boot
# state machine:
#   is the firmware's reply ever *accepted* (does the code that clears the
#   "waiting" bit 0x8000 run), what value does the dispatcher store, and which
#   branch does the retry loop take?
#
# libmnl.so loads at a fixed address under qemu-armhf (the whole file is mapped
# r-x, so vaddr == base + file offset):
#
#   0x409bb000  r-xp  /root/mnld-lite/libmnl.so   (1 979 168 bytes)
#
# usage: gdbtrace.sh <label>
set -u
cd /root/mnld-lite
LABEL="${1:-run}"

cat > /tmp/trace-$LABEL.gdb <<'EOF'
set pagination off
set confirm off
set breakpoint pending on
set $base = 0x409bb000
file /root/mnld-lite/mnld-lite-fake
target remote :12345
info proc mappings
break *($base+0x9dda)
commands
  silent
  printf "  [9DDA] REPLY ACCEPTED: clearing status bit 0x8000\n"
  continue
end
break *($base+0x9da6)
commands
  silent
  printf "  [9DA6] handler: clearing status bit 0x4000\n"
  continue
end
break *($base+0x627c)
commands
  silent
  printf "  [627C] state compare: r6=%u expected=%u\n", $r6, *(unsigned int*)($sp+84)
  continue
end
break *($base+0x62e4)
commands
  silent
  printf "  [62E4] retry path (retry cnt r4=%d)\n", $r4
  continue
end
break *($base+0x6352)
commands
  silent
  printf "  [6352] BootCode hang up in stage1\n"
  continue
end
break *($base+0x61de)
commands
  silent
  printf "  [61DE] send announce (retry r4=%d)\n", $r4
  continue
end
continue
EOF

rm -f /tmp/gdbrun-$LABEL.log
(sleep 2; gdb-multiarch -batch -x /tmp/trace-$LABEL.gdb) > /tmp/gdbtrace-$LABEL.log 2>&1 &
GDBPID=$!
qemu-armhf -g 12345 -L /root/armhf \
	-E LD_LIBRARY_PATH=/root/armhf:/root/mnld-lite \
	-E LD_PRELOAD=/root/libbionicshim.so \
	./mnld-lite-fake fake 12 0xfe > /tmp/gdbrun-$LABEL.log 2>&1
wait $GDBPID 2>/dev/null
echo "===== gdb trace [$LABEL]"
grep -E "\*\*\*|\[9D|\[62|\[61|\[6352|libmnl.so" /tmp/gdbtrace-$LABEL.log | head -80
echo "===== guest frames"
grep -o "FAKEFW: RX [0-9]*" /tmp/gdbrun-$LABEL.log | sort | uniq -c | tr '\n' ' '
echo
