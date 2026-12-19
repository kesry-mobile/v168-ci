#!/bin/sh
# ep1x: controlled experiment.  Rebuild the adb gadget with tracing on, then
# dump everything the musb/ffs layers say about ep1 (the ffs OUT endpoint that
# never receives) next to ep2/ep3 (the working ACM console endpoints).
#
# Run it with systemd-run so the console restart inside v168-adb2 cannot kill
# it:  systemd-run --unit=ep1x --collect /bin/sh /mnt/userdata/local/tmp/ep1x.sh
T=/sys/kernel/debug/tracing
M=/sys/kernel/debug/usb/musb-hdrc.1.auto
U=/mnt/userdata/local/tmp
OUT=$U/ep1x.txt
exec >> $OUT 2>&1
echo "=== ep1x start $(date -u 2>/dev/null) ==="
mount -t debugfs none /sys/kernel/debug 2>/dev/null

cd $T || exit 1
echo 0 > tracing_on
echo > trace
for e in usb_ep_queue usb_ep_enable usb_ep_disable usb_ep_dequeue usb_ep_alloc_request \
	usb_ep_free_request usb_ep_set_halt usb_gadget_giveback_request \
	usb_gadget_connect usb_gadget_disconnect usb_gadget_set_state; do
	echo 1 > events/gadget/$e/enable 2>/dev/null
done
for e in musb_req_enq musb_req_start musb_req_rx musb_req_tx musb_req_gb musb_req_free \
	musb_req_deq musb_state; do
	echo 1 > events/musb/$e/enable 2>/dev/null
done
echo 1 > events/musb/enable 2>/dev/null
for e in musb_writeb musb_writew musb_writel musb_urb_enq musb_urb_start musb_urb_tx \
	musb_urb_rx musb_urb_gb musb_urb_deq; do
	echo 0 > events/musb/$e/enable 2>/dev/null
done

echo "--- regdump BEFORE reinit ---"
cat $M/regdump 2>&1
echo "--- adbd fds before ---"
ls -l /proc/$(pidof adbd)/fd 2>/dev/null | grep -E 'ep[0-9]|usb-ffs'

echo 1 > tracing_on
echo "--- restarting v168-adb2 ---"
systemctl restart v168-adb2.service
sleep 22
echo "--- udc after reinit: [$(cat /sys/class/udc/*/state 2>&1 | head -1)] gadget=[$(cat /sys/kernel/config/usb_gadget/g1/UDC 2>&1)]"
echo "--- adbd: pid=[$(pidof adbd 2>/dev/null)]"
ls -l /proc/$(pidof adbd)/fd 2>/dev/null | grep -E 'ep[0-9]|usb-ffs'
echo "--- regdump AFTER reinit ---"
cat $M/regdump 2>&1
echo "--- every ep1 line in trace ---"
grep -a ep1 $T/trace
echo "--- pkt_sz / hw_ep lines (all endpoints) ---"
grep -aE 'pkt_sz|hw_ep' $T/trace
echo "--- usb_ep_enable lines ---"
grep -a 'usb_ep_enable' $T/trace
echo "--- trace lines: $(wc -l < $T/trace) ---"
echo "--- NOW WAITING 70s for the host to write; trigger adb on the PC ---"
sleep 70
echo "--- after the wait: ep1 lines ---"
grep -a ep1 $T/trace | tail -40
echo "--- after the wait: regdump ---"
cat $M/regdump 2>&1
echo "--- after the wait: adbd fds ---"
ls -l /proc/$(pidof adbd)/fd 2>/dev/null | grep -E 'ep[0-9]|usb-ffs'
echo "--- adbd trace tail ---"
tail -n 8 /var/log/adbd-trace.log 2>/dev/null
echo "--- v168-adb2 log tail ---"
tail -n 20 /var/log/v168-adb2.log 2>/dev/null
cp $T/trace $U/ep1x-trace.txt 2>/dev/null
chmod 666 $U/ep1x.txt $U/ep1x-trace.txt 2>/dev/null
echo "=== ep1x done $(date -u 2>/dev/null) ==="
