#!/bin/sh
# V168: 启动 USB 串口（configfs ACM gadget → /dev/ttyGS0）。
#
# initramfs 的 init 在 switch_root 前会把它的 acm gadget 拆掉（USB 交回给 rootfs），
# 所以 rootfs 这边要自己再建一个；之后 serial-getty@ttyGS0.service（autologin root）
# 就能在 USB 串口上给一个免密登录的 root shell。
set -e

mountpoint -q /sys/kernel/config 2>/dev/null || mount -t configfs none /sys/kernel/config

G=/sys/kernel/config/usb_gadget/v168usb
[ -d "$G" ] && { echo "v168-usbserial: gadget already exists"; exit 0; }
mkdir -p "$G"
echo 0x1d6b > "$G/idVendor"       # Linux Foundation
echo 0x0104 > "$G/idProduct"      # Multifunction Composite Gadget
echo 0x0100 > "$G/bcdDevice"
echo 0x0200 > "$G/bcdUSB"
mkdir -p "$G/strings/0x409"
echo "v168" > "$G/strings/0x409/manufacturer"
echo "v168 debian usb serial" > "$G/strings/0x409/product"
echo "v168-debian" > "$G/strings/0x409/serialnumber"
mkdir -p "$G/configs/c.1/strings/0x409"
echo "acm" > "$G/configs/c.1/strings/0x409/configuration"
mkdir -p "$G/functions/acm.gs0"
ln -sfn "$G/functions/acm.gs0" "$G/configs/c.1/acm.gs0"

UDC=$(ls /sys/class/udc 2>/dev/null | head -1)
[ -n "$UDC" ] || { echo "v168-usbserial: no UDC registered" >&2; exit 1; }
echo "$UDC" > "$G/UDC"
echo "v168-usbserial: bound $UDC -> /dev/ttyGS0"
