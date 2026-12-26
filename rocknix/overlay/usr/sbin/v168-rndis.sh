#!/bin/sh
# V168 纯 RNDIS USB 网卡（按用户要求去掉串口，默认 USB 网络）。
# 为什么不用 ROCKNIX 默认的 NCM：默认 NCM 用 VID:PID 1d6b:0104，用户之前在 Windows 里对 1d6b:0104 手动指定过 RNDIS 驱动，
# Windows 把这个硬件 ID 永久缓存成了 RNDIS 驱动，之后不管挂 NCM 还是什么都会拿 RNDIS 驱动去启动并报“代码 10”。
# 这里用纯 RNDIS（rndis.usb0）+ 完整的微软 OS 描述符（os_desc 目录里必须有指向 configs/c.1 的软链才会发送兼容 ID）
# + 全新的 idProduct 0x010a（未被 Windows 旧驱动缓存污染过），不带串口。
# 脚本内绝不调用 systemctl（避免与 systemd 依赖互等死锁），也不 rmdir 任何 configfs 目录。

SYSG=/sys/kernel/config/usb_gadget
G=$SYSG/rndisdev

[ -d "$SYSG" ] || exit 0

echo "v168-rndis: starting" >/dev/kmsg

# 1) 解绑所有 gadget 的 UDC，杀掉握着 ttyGS* 的残留进程
for g in "$SYSG"/*; do
	[ -d "$g" ] || continue
	echo "" > "$g/UDC" 2>/dev/null
done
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

# 2) 把控制器角色经 none 切到 device
for rp in /sys/class/usb_role/*/role; do
	[ -f "$rp" ] || continue
	echo none > "$rp" 2>/dev/null
done
sleep 1
for rp in /sys/class/usb_role/*/role; do
	[ -f "$rp" ] || continue
	echo device > "$rp" 2>/dev/null || true
done
sleep 1

# 3) 只删符号链接（绝不 rmdir 任何目录）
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

# 4) 建纯 RNDIS gadget（全新目录 rndisdev，全新 idProduct 0x010a）
mkdir -p "$G/strings/0x409" "$G/configs/c.1/strings/0x409" "$G/functions/rndis.usb0" 2>/dev/null
echo "0x0200" > "$G/bcdUSB"
echo "0x1d6b" > "$G/idVendor"
echo "0x010a" > "$G/idProduct"
echo "0xEF" > "$G/bDeviceClass"
echo "0x04" > "$G/bDeviceSubClass"
echo "0x01" > "$G/bDeviceProtocol"
echo "ROCKNIX" > "$G/strings/0x409/manufacturer"
echo "V168 USB Network" > "$G/strings/0x409/product"
echo "v168usbnet01" > "$G/strings/0x409/serialnumber"
echo "RNDIS" > "$G/configs/c.1/strings/0x409/configuration"
echo "0xC0" > "$G/configs/c.1/bmAttributes"
echo "0xFA" > "$G/configs/c.1/MaxPower"

echo "RNDIS" > "$G/functions/rndis.usb0/os_desc/interface.rndis/compatible_id"
echo "5162001" > "$G/functions/rndis.usb0/os_desc/interface.rndis/sub_compatible_id"
echo "02:1d:6b:00:00:02" > "$G/functions/rndis.usb0/dev_addr"
echo "02:1d:6b:00:00:01" > "$G/functions/rndis.usb0/host_addr"
ln -s "$G/functions/rndis.usb0" "$G/configs/c.1/rndis.usb0"

echo "0xcd" > "$G/os_desc/b_vendor_code"
echo "MSFT100" > "$G/os_desc/qw_sign"
[ -L "$G/os_desc/c.1" ] || ln -s "$G/configs/c.1" "$G/os_desc/c.1"
echo "1" > "$G/os_desc/use"

# 5) 绑 UDC（重试几次，期间确认角色保持 device）
UDC=$(ls /sys/class/udc 2>/dev/null | head -n 1)
i=0
BOUND=0
while [ "$i" -lt 10 ]; do
	for rp in /sys/class/usb_role/*/role; do
		[ -f "$rp" ] && echo device > "$rp" 2>/dev/null
	done
	if [ -n "$UDC" ] && echo "$UDC" > "$G/UDC" 2>/dev/null; then
		BOUND=1
		break
	fi
	i=$((i + 1))
	sleep 1
done

if [ "$BOUND" != 1 ]; then
	echo "v168-rndis: failed to bind UDC '$UDC'" >/dev/kmsg
	exit 1
fi

# 6) 按 MAC 地址找网卡当前接口名，配 IP 和 DHCP（NetworkManager 的 unmanaged-devices 已包含 gadget/usb0）
setup_net() {
	NEWIF=""
	for af in /sys/class/net/*/address; do
		if [ "$(cat "$af" 2>/dev/null)" = "02:1d:6b:00:00:02" ]; then
			d=${af%/address}
			NEWIF=${d##*/}
			break
		fi
	done
	[ -n "$NEWIF" ] || return 1
	ip addr flush dev "$NEWIF" 2>/dev/null
	ip address add 169.254.170.2/16 dev "$NEWIF" 2>/dev/null
	ip link set "$NEWIF" up 2>/dev/null
	cat > /run/v168-rndis-dhcp.conf <<EOF2
interface $NEWIF
start 169.254.170.1
end 169.254.170.1
opt subnet 255.255.0.0
opt lease 86400
max_leases 1
lease_file /dev/null
pidfile /run/v168-rndis-dhcp.pid
remaining no
EOF2
	killall udhcpd 2>/dev/null
	/usr/sbin/udhcpd -S /run/v168-rndis-dhcp.conf 2>/dev/null || true
	return 0
}

i=0
while [ "$i" -lt 8 ]; do
	if setup_net; then
		break
	fi
	i=$((i + 1))
	sleep 1
done

echo "v168-rndis: ready (iface=${NEWIF:-?}, UDC=$(cat "$G/UDC"), state=$(cat /sys/class/udc/*/state 2>/dev/null), role=$(cat /sys/class/usb_role/*/role 2>/dev/null))" >/dev/kmsg

# 7) 看护循环（纯 shell 和 /sys 操作，不调 systemctl）
while true; do
	sleep 5
	CURROLE=$(cat /sys/class/usb_role/*/role 2>/dev/null | head -n 1)
	if [ -n "$CURROLE" ] && [ "$CURROLE" != "device" ]; then
		for rp in /sys/class/usb_role/*/role; do
			[ -f "$rp" ] && echo device > "$rp" 2>/dev/null
		done
		echo "v168-rndis: role was '$CURROLE', switched back to device" >/dev/kmsg
	fi
	if [ -n "$UDC" ] && [ -z "$(cat "$G/UDC" 2>/dev/null)" ]; then
		echo "$UDC" > "$G/UDC" 2>/dev/null
		sleep 2
		setup_net
		echo "v168-rndis: rebound UDC $UDC" >/dev/kmsg
	fi
	if ! pgrep -x udhcpd >/dev/null 2>&1; then
		setup_net
	fi
done
