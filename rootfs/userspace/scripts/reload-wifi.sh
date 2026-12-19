set -u
M=/usr/lib/modules/$(uname -r)
echo "=== rmmod stack ==="
for m in wlan_gen2 mtk_wmt_detect mtk_wmt_wifi_soc mtk_stp_wmt_soc; do
  /usr/bin/busybox rmmod $m 2>&1; echo "rmmod $m rc=$?"
done
sleep 1
echo "remaining: $(cat /proc/modules | awk '{print $1}' | tr '\n' ' ')"
echo "=== insmod stack ==="
/usr/bin/busybox insmod $M/mtk_stp_wmt_soc.ko; echo "stp rc=$?"
/usr/bin/busybox insmod $M/mtk_wmt_wifi_soc.ko; echo "wsoc rc=$?"
/usr/bin/busybox insmod $M/wlan_gen2.ko; echo "wlan rc=$?"
/usr/bin/busybox insmod $M/mtk_wmt_detect.ko; echo "detect rc=$?"
echo "=== trigger SOC init ==="
timeout 40 /usr/local/bin/wmt-init 2>&1
echo "=== WiFi function ON ==="
( printf '1' > /dev/wmtWifi; echo "wifi-power-write rc=$?" ) &
WP=$!
i=1
while [ $i -le 15 ]; do
  n=$(ls /sys/class/net/ | tr '\n' ' ')
  echo "t+${i}s net=[$n]"
  case "$n" in *wlan*) echo "WLAN0 APPEARED"; break;; esac
  sleep 1; i=$((i+1))
done
wait $WP 2>/dev/null || true
echo "=== dmesg (last 40) ==="
dmesg | tail -40
echo "=== final net devices ==="; ls /sys/class/net/
