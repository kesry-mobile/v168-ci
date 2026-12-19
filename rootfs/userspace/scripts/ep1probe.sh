#!/bin/sh
# ep1probe: rebuild the adb gadget with tracing on, so the musb driver logs the
# per-endpoint programming (hw_epN maxpacket / fifo / csr) and we can see
# whether anything ever arrives on the ffs OUT endpoint (ep1).
#
# Runs detached: it restarts v168-adb2, which stops the serial console first,
# so it must not depend on the shell that started it.  Output lands in
# /mnt/userdata/local/tmp/ep1probe.txt (readable from Android afterwards).
T=/sys/kernel/debug/tracing
OUT=/mnt/userdata/local/tmp/ep1probe.txt
U=/mnt/userdata/local/tmp
{
echo "=== ep1probe start $(date -u 2>/dev/null) ==="
mount -t debugfs none /sys/kernel/debug 2>/dev/null
mkdir -p $U
echo "--- adbd fds before ---"
ls -l /proc/$(pidof adbd)/fd 2>/dev/null
echo "--- udc/config before ---"
echo "udc=[$(cat /sys/class/udc/*/state 2>&1 | head -1)]"
ls /sys/kernel/config/usb_gadget/g1/functions/ 2>&1

cd $T || exit 1
echo 0 > tracing_on
echo > trace
for e in usb_ep_queue usb_ep_enable usb_ep_disable usb_ep_dequeue \
	usb_ep_alloc_request usb_ep_free_request usb_gadget_giveback_request \
	usb_gadget_connect usb_gadget_disconnect usb_gadget_set_state; do
	echo 1 > events/gadget/$e/enable 2>/dev/null
done
for e in musb_req_enq musb_req_start musb_req_rx musb_req_tx musb_req_gb musb_req_free musb_state; do
	echo 1 > events/musb/$e/enable 2>/dev/null
done
# the driver's plain text logs live in the 'musb' event class as musb_log
echo 1 > events/musb/enable 2>/dev/null
for e in musb_writeb musb_writew musb_writel musb_urb_enq musb_urb_start musb_urb_tx musb_urb_rx musb_urb_gb musb_urb_deq; do
	echo 0 > events/musb/$e/enable 2>/dev/null
done
echo 1 > tracing_on
echo "--- restarting v168-adb2 (stops+restarts console; endpoint re-program) ---"
systemctl restart v168-adb2.service
sleep 45
echo 0 > tracing_on
echo "--- endpoint programming lines (hw_epN) ---"
grep -aE "hw_ep[0-9]" trace | head -40
echo "--- all ep1 lines ---"
grep -aE "ep1" trace | head -40
echo "--- ep2 lines (console, for comparison) ---"
grep -aE "ep2" trace | head -20
echo "--- usb_ep_enable/disable ---"
grep -aE "usb_ep_enable|usb_ep_disable" trace | head -20
echo "--- trace total lines: $(wc -l < trace) ---"
echo "--- after: udc/config ---"
echo "udc=[$(cat /sys/class/udc/*/state 2>&1 | head -1)] gadget=[$(cat /sys/kernel/config/usb_gadget/g1/UDC 2>&1)]"
ls -l /proc/$(pidof adbd)/fd 2>/dev/null
echo "--- adbd trace tail ---"
tail -n 12 /mnt/userdata/local/tmp/adbd-trace.log 2>/dev/null
echo "--- v168-adb2 log tail ---"
tail -n 15 /var/log/v168-adb2.log 2>/dev/null
cp /sys/kernel/debug/tracing/trace $U/ep1probe-trace.txt 2>/dev/null
chmod 666 $U/ep1probe.txt $U/ep1probe-trace.txt 2>/dev/null
echo "=== ep1probe done $(date -u 2>/dev/null) ==="
} >> $OUT 2>&1
