#!/bin/sh
# ep1reg: register-level capture of what musb does with ep1out's RX request.
# Everything (readb/writew/...) is enabled, so the trace is dumped to userdata
# and grepped while still on the device.
T=/sys/kernel/debug/tracing
U=/mnt/userdata/local/tmp
OUT=$U/ep1reg.txt
exec >> $OUT 2>&1
echo "=== ep1reg start $(date -u 2>/dev/null) ==="
mount -t debugfs none /sys/kernel/debug 2>/dev/null
cd $T || exit 1
echo 0 > tracing_on
echo > trace
for e in usb_ep_queue usb_ep_enable usb_ep_disable usb_ep_dequeue usb_gadget_giveback_request; do
	echo 1 > events/gadget/$e/enable 2>/dev/null
done
echo 1 > events/musb/enable 2>/dev/null
echo 1 > tracing_on
echo "--- tracing everything; waiting 35s for the host to write ---"
sleep 35
echo 0 > tracing_on
echo "--- regdump ---"
cat /sys/kernel/debug/usb/musb-hdrc.1.auto/regdump 2>&1
echo "--- DMA channel status lines ---"
grep -aE 'hsdma|DMA_CNTL|dma_cntl' $T/trace | tail -20
echo "--- anything mentioning ep1 ---"
grep -aE 'ep1' $T/trace | tail -60
echo "--- rxcsr lines (all eps) after adb traffic ---"
grep -aE 'rxcsr' $T/trace | tail -30
echo "--- musb_req events for OUT eps ---"
grep -aE 'musb_req_(enq|rx|gb|free|deq)' $T/trace | tail -40
echo "--- trace lines: $(wc -l < $T/trace) ---"
cp $T/trace $U/ep1reg-trace.txt 2>/dev/null
chmod 666 $U/ep1reg.txt $U/ep1reg-trace.txt 2>/dev/null
echo "=== ep1reg done $(date -u 2>/dev/null) ==="
