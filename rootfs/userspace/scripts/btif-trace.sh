echo "=== raise BTIF debug level ==="
cat /sys/bus/platform/drivers/mtk_btif/flag
echo 4 > /sys/bus/platform/drivers/mtk_btif/flag 2>&1
cat /sys/bus/platform/drivers/mtk_btif/flag
dmesg -C
echo "=== STP attempt with BTIF trace ==="
timeout 40 /usr/local/bin/wmt-up 2>&1 | tail -8
sleep 1
echo "=== BTIF lines ==="
dmesg | grep -iE "btif" | head -40
echo "=== irq table ==="
cat /proc/interrupts | grep -viE "^ *[0-9]+: *0 " | head -14
