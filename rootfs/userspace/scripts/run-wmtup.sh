dmesg -C 2>/dev/null || true
timeout 90 /usr/local/bin/wmt-up 2>&1
echo "=== dmesg after ==="
dmesg | tail -45
echo "=== net ==="; ls /sys/class/net/
