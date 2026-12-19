set -u
echo "=== echo 1 > /dev/wmtWifi (bg, may block) ==="
( printf '1' > /dev/wmtWifi ; echo "write rc=$?" ) &
WPID=$!
i=1
while [ $i -le 12 ]; do
  echo "t+${i}s net=[$(ls /sys/class/net/ | tr '\n' ' ')]"
  sleep 1; i=$((i+1))
done
wait $WPID 2>/dev/null || true
echo "=== dmesg tail 50 ==="
dmesg | tail -50
echo "=== net devices ==="; ls /sys/class/net/
