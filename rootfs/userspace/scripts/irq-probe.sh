echo "=== interrupts BEFORE ==="
cat /proc/interrupts | grep -iE "btif|apdma|227|225|240|113|114|Error|wmt" | head -20
cp /proc/interrupts /tmp/irq.before
echo "=== second STP attempt ==="
timeout 40 /usr/local/bin/wmt-up 2>&1 | tail -12
sleep 2
echo "=== interrupts AFTER (delta) ==="
cat /proc/interrupts | grep -iE "btif|apdma|227|225|240|113|114|Error|wmt" | head -20
echo "=== BTIF driver attrs ==="
ls /sys/bus/platform/drivers/mtk_btif/ 2>&1
cat /sys/bus/platform/drivers/mtk_btif/flag 2>&1 | head -5
echo "=== BTIF device sysfs ==="
ls /sys/bus/platform/devices/1100c000.btif/ 2>&1
