#!/bin/sh
# fakefw-test.sh -- drive libmnl.so against a controllable fake CONNSYS
# firmware (socketpair) and summarise the frames the library sends, so the boot
# state machine can be probed without touching the phone.
set -u
cd /root/mnld-lite
W=/root/gpswd
mkdir -p $W

run() {
	label="$1"
	rm -f /tmp/fakefw-$label.log
	MNL_WORKDIR=$W timeout 40 qemu-armhf -L /root/armhf \
		-E LD_LIBRARY_PATH=/root/armhf:/root/mnld-lite \
		-E LD_PRELOAD=/root/libbionicshim.so \
		./mnld-lite-fake fake 14 0xfe > /tmp/fakefw-$label.log 2>&1
	echo "===== $label"
	echo -n "   library TX: "
	grep -o "FAKEFW: RX [0-9]*" /tmp/fakefw-$label.log | sort | uniq -c | tr '\n' ' '
	echo
	echo -n "   fake FW TX: "
	grep -o "FAKEFW: TX [0-9]*" /tmp/fakefw-$label.log | sort | uniq -c | tr '\n' ' '
	echo
	grep -E "EVENT|RESULT|STATE=|mnl_run ->|FAKEFW: started|reply=" /tmp/fakefw-$label.log | sed 's/^/   /'
}

unset MNL_FAKE_REPLY MNL_FAKE_LEN MNL_FAKE_ONCE MNL_FAKE_DELAYMS 2>/dev/null
run noreply

MNL_FAKE_REPLY=aaf00e0031fe000043130000000000009301aa0f
MNL_FAKE_LEN=116
MNL_FAKE_DELAYMS=15
export MNL_FAKE_REPLY MNL_FAKE_LEN MNL_FAKE_DELAYMS
run realrep

unset MNL_FAKE_LEN
run realrep-all

echo ALLDONE
