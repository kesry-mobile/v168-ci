set -u
M=/usr/lib/modules/$(uname -r)
echo "=== insmod wlan_gen2 ==="
timeout 60 /usr/bin/busybox insmod $M/wlan_gen2.ko 2>&1; echo "rc=$?"
sleep 3
echo "=== modules ==="; cat /proc/modules | awk '{print $1}'
echo "=== net devices ==="; ls /sys/class/net/
echo "=== platform drivers (wifi) ==="; ls /sys/bus/platform/drivers/ | grep -iE "wifi|wlan"
echo "--- bound? ---"; ls -l /sys/bus/platform/devices/180f0000.wifi/driver 2>&1
echo "=== dmesg (last 45) ==="; dmesg | tail -45
