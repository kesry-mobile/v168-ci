#!/bin/sh
# 在 USB ACM 串口 /dev/ttyGS0 上提供一个 root 终端（不弹密码框，打开电脑上的串口工具即可操作）。
# 设备节点在 gadget 绑上 UDC 后才创建，所以先等它出现；退出后隔 1 秒重开。
while true; do
	[ -c /dev/ttyGS0 ] || { sleep 2; continue; }
	if [ -x /sbin/agetty ]; then
		/sbin/agetty -n -l /bin/sh ttyGS0 115200 vt100 >/dev/null 2>&1
	elif [ -x /usr/sbin/agetty ]; then
		/usr/sbin/agetty -n -l /bin/sh ttyGS0 115200 vt100 >/dev/null 2>&1
	else
		/bin/busybox setsid /bin/sh -i </dev/ttyGS0 >/dev/ttyGS0 2>&1
	fi
	sleep 1
done
