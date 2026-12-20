#!/bin/sh
# V168: USB gadget = RNDIS（网络，优先）+ ACM（串口）
#   * 网络：usb0，固定 IP 10.42.2.2/24（不设网关）——主机侧给 10.42.2.1 之类即可互通；
#   * 串口：/dev/ttyGS0（serial-getty@ttyGS0 自动登录 root，见 autologin.conf）。
# initramfs 的 init 在 switch_root 前会拆掉它自己的 acm gadget，所以 rootfs 这里重建。
set -e

mountpoint -q /sys/kernel/config 2>/dev/null || mount -t configfs none /sys/kernel/config

G=/sys/kernel/config/usb_gadget/v168usb
if [ -d "$G" ] && [ -s "$G/UDC" ]; then
	echo "v168-usb: gadget already bound"; exit 0
fi
mkdir -p "$G"
echo 0x1d6b > "$G/idVendor"
echo 0x0104 > "$G/idProduct"
echo 0x0100 > "$G/bcdDevice"
echo 0x0200 > "$G/bcdUSB"
mkdir -p "$G/strings/0x409"
echo "v168" > "$G/strings/0x409/manufacturer"
echo "v168 debian usb net+serial" > "$G/strings/0x409/product"
echo "v168-debian" > "$G/strings/0x409/serialnumber"
mkdir -p "$G/configs/c.1/strings/0x409"
echo "rndis+acm" > "$G/configs/c.1/strings/0x409/configuration"

# 1) 网络：RNDIS 先挂（优先）
mkdir -p "$G/functions/rndis.usb0"
echo "02:1a:11:00:00:01" > "$G/functions/rndis.usb0/dev_addr" 2>/dev/null || true
echo "02:1a:11:00:00:02" > "$G/functions/rndis.usb0/host_addr" 2>/dev/null || true
ln -sfn "$G/functions/rndis.usb0" "$G/configs/c.1/rndis.usb0"

# 2) 串口：ACM
mkdir -p "$G/functions/acm.gs0"
ln -sfn "$G/functions/acm.gs0" "$G/configs/c.1/acm.gs0"

UDC=$(ls /sys/class/udc 2>/dev/null | head -1)
[ -n "$UDC" ] || { echo "v168-usb: no UDC registered" >&2; exit 1; }
echo "$UDC" > "$G/UDC"

# usb0：固定 IP 10.42.2.2/24，不设网关（不加 default 路由）
i=0
while [ ! -e /sys/class/net/usb0 ] && [ "$i" -lt 50 ]; do i=$((i + 1)); sleep 0.1; done
if [ -e /sys/class/net/usb0 ]; then
	ip link set usb0 up
	ip addr replace 10.42.2.2/24 dev usb0
	echo "v168-usb: usb0 up 10.42.2.2/24 (no gateway)"
fi
echo "v168-usb: bound $UDC (rndis.usb0 + acm.gs0)"
