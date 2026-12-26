#!/bin/sh
# V168 USB 复合设备服务（独立服务运行，不与 rocknix-autostart 互相等待）。
# 规则：
#   - 不调用任何 rmdir（避免 gserial_free_port 在 D 状态永久等待）；
#   - 所有 systemctl 加 timeout，start 一律加 --no-block；
#   - 先解绑所有 UDC、删配置里的符号链接，再在独立目录 v168usb 里先链接 rndis.usb0、后链接 acm.gs0；
#   - 网卡按 MAC 地址（02:1d:6b:00:00:02）找当前实际接口名（udev 会把 usb0 改名成 gadget）；
#   - 角色保持 device，最后启动 v168-serial-getty.service 后进入后台看护循环。

SYSG=/sys/kernel/config/usb_gadget
G=$SYSG/v168usb

set_role_device() {
	for rp in /sys/class/usb_role/*/role; do
		[ -f "$rp" ] || continue
		echo device > "$rp" 2>/dev/null || true
	done
	return 0
}

echo "v168-usb: starting (no rmdir)" >/dev/kmsg

# 1) 确保旧终端服务没在开着串口（带超时，不阻塞）
timeout 6 systemctl stop v168-serial-getty.service 2>/dev/null || true

# 2) 解绑所有 UDC
for g in "$SYSG"/*; do
	[ -d "$g" ] || continue
	echo "" > "$g/UDC" 2>/dev/null
done

# 3) 杀掉还握着 ttyGS* 的残留进程
for p in /proc/[0-9]*; do
	pid=${p#/proc/}
	[ "$pid" = "$$" ] && continue
	for fd in "$p"/fd/*; do
		case "$(readlink "$fd" 2>/dev/null)" in
			/dev/ttyGS*)
				kill -9 "$pid" 2>/dev/null
				break
				;;
		esac
	done
done
killall udhcpd 2>/dev/null
sleep 1

# 4) 角色切到 device
set_role_device

# 5) 只删符号链接（不 rmdir 目录）
for g in "$SYSG"/*; do
	[ -d "$g" ] || continue
	for l in "$g"/os_desc/*; do
		[ -L "$l" ] && rm -f "$l"
	done
	for cfg in "$g"/configs/*; do
		[ -d "$cfg" ] || continue
		for l in "$cfg"/*; do
			[ -L "$l" ] && rm -f "$l"
		done
	done
done

# 6) 建复合 gadget：先网络，后串口
mkdir -p "$G/strings/0x409" "$G/configs/c.1/strings/0x409" "$G/functions/rndis.usb0" "$G/functions/acm.gs0" 2>/dev/null
echo "0x0200" > "$G/bcdUSB"
echo "0x1d6b" > "$G/idVendor"
echo "0x0108" > "$G/idProduct"
echo "0xEF" > "$G/bDeviceClass"
echo "0x04" > "$G/bDeviceSubClass"
echo "0x01" > "$G/bDeviceProtocol"
echo "ROCKNIX" > "$G/strings/0x409/manufacturer"
echo "V168 Network + Serial" > "$G/strings/0x409/product"
echo "v168usb0001" > "$G/strings/0x409/serialnumber"
echo "RNDIS+ACM" > "$G/configs/c.1/strings/0x409/configuration"
echo "0xC0" > "$G/configs/c.1/bmAttributes"
echo "0xFA" > "$G/configs/c.1/MaxPower"

echo "RNDIS" > "$G/functions/rndis.usb0/os_desc/interface.rndis/compatible_id"
echo "5162001" > "$G/functions/rndis.usb0/os_desc/interface.rndis/sub_compatible_id"
echo "02:1d:6b:00:00:02" > "$G/functions/rndis.usb0/dev_addr"
echo "02:1d:6b:00:00:01" > "$G/functions/rndis.usb0/host_addr"

echo "0xcd" > "$G/os_desc/b_vendor_code"
echo "MSFT100" > "$G/os_desc/qw_sign"
[ -L "$G/os_desc/c.1" ] || ln -s "$G/configs/c.1" "$G/os_desc/c.1"
echo "1" > "$G/os_desc/use"

rm -f "$G/configs/c.1/rndis.usb0" "$G/configs/c.1/acm.gs0" 2>/dev/null
ln -s "$G/functions/rndis.usb0" "$G/configs/c.1/rndis.usb0"
ln -s "$G/functions/acm.gs0" "$G/configs/c.1/acm.gs0"

# 7) 绑 UDC
set_role_device
UDC=$(ls /sys/class/udc 2>/dev/null | head -n 1)
i=0
BOUND=0
while [ "$i" -lt 8 ]; do
	if [ -n "$UDC" ] && echo "$UDC" > "$G/UDC" 2>/dev/null; then
		BOUND=1
		break
	fi
	i=$((i + 1))
	sleep 1
done

if [ "$BOUND" != 1 ]; then
	echo "v168-usb: failed to bind UDC '$UDC'" >/dev/kmsg
	exit 1
fi

# 8) 按 MAC 地址找网卡接口当前名（避免 usb0 被改名成 gadget 后拿错名字）
NEWIF=""
i=0
while [ "$i" -lt 8 ]; do
	for af in /sys/class/net/*/address; do
		if [ "$(cat "$af" 2>/dev/null)" = "02:1d:6b:00:00:02" ]; then
			d=${af%/address}
			NEWIF=${d##*/}
			break
		fi
	done
	[ -n "$NEWIF" ] && break
	i=$((i + 1))
	sleep 1
done

if [ -n "$NEWIF" ]; then
	timeout 5 nmcli device set "$NEWIF" managed no >/dev/null 2>&1 || true
	ip addr flush dev "$NEWIF" 2>/dev/null
	ip address add 169.254.170.2/16 dev "$NEWIF" 2>/dev/null
	ip link set "$NEWIF" up 2>/dev/null
	cat > /run/v168-udhcpd.conf <<EOF2
interface $NEWIF
start 169.254.170.1
end 169.254.170.1
opt subnet 255.255.0.0
option msstaticroutes 0.0.0.0/32 169.254.170.2
opt lease 86400
max_leases 1
lease_file /dev/null
pidfile /run/v168-udhcpd.pid
remaining no
EOF2
	timeout 5 /usr/sbin/udhcpd -S /run/v168-udhcpd.conf 2>/dev/null || true
fi

echo "v168-usb: composite ready (iface=${NEWIF:-?}, UDC=$(cat "$G/UDC"), state=$(cat /sys/class/udc/*/state 2>/dev/null | tr '\n' ' '), role=$(cat /sys/class/usb_role/*/role 2>/dev/null | tr '\n' ' '))" >/dev/kmsg

# 9) 串口终端服务最后启动（--no-block + timeout，不在这里等它）
timeout 5 systemctl start --no-block v168-serial-getty.service 2>/dev/null || true

# 10) 后台看护循环（服务本身 Type=simple 持续运行）
while true; do
	sleep 5
	CURROLE=$(cat /sys/class/usb_role/*/role 2>/dev/null | head -n 1)
	if [ -n "$CURROLE" ] && [ "$CURROLE" != "device" ]; then
		set_role_device
		echo "v168-usb: role was '$CURROLE', switched back to device" >/dev/kmsg
	fi
	if [ -n "$UDC" ] && [ -z "$(cat "$G/UDC" 2>/dev/null)" ]; then
		echo "$UDC" > "$G/UDC" 2>/dev/null
		echo "v168-usb: rebound UDC $UDC" >/dev/kmsg
	fi
done
