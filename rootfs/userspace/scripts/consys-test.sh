set -u
echo "=== version ==="; uname -r; uptime
echo "=== push + load ==="
KVER=$(uname -r)
mkdir -p /usr/lib/modules/$KVER
M=/usr/lib/modules/$KVER
for m in libarc4 cfg80211 mac80211 mtk_stp_wmt_soc mtk_wmt_wifi_soc mtk_wmt_detect; do
  [ -f $M/$m.ko ] || { echo "missing $M/$m.ko"; continue; }
done
/usr/bin/busybox insmod $M/libarc4.ko 2>&1; echo "libarc4 rc=$?"
/usr/bin/busybox insmod $M/cfg80211.ko 2>&1; echo "cfg80211 rc=$?"
/usr/bin/busybox insmod $M/mac80211.ko 2>&1; echo "mac80211 rc=$?"
/usr/bin/busybox insmod $M/mtk_stp_wmt_soc.ko 2>&1; echo "stp_wmt rc=$?"
/usr/bin/busybox insmod $M/mtk_wmt_wifi_soc.ko 2>&1; echo "wifi_soc rc=$?"
/usr/bin/busybox insmod $M/mtk_wmt_detect.ko 2>&1; echo "detect rc=$?"
echo "=== modules loaded ==="; cat /proc/modules | awk '{print $1}'
echo "=== trigger ==="
chmod 755 /usr/local/bin/wmt-init
timeout 40 /usr/local/bin/wmt-init 2>&1; echo "trigger rc=$?"
sleep 2
echo "=== dmesg (consys/wmt/detect/reserved) ==="
dmesg | grep -iE "consys|wmt|emi|reserved memory|pinctrl|power-domains|genpd" | tail -30
echo "=== platform driver + binding ==="
ls /sys/bus/platform/drivers/ | grep -iE "wmt|wifi" 
ls -l /sys/bus/platform/drivers/mtk_wmt/ 2>&1 | head
echo "--- device bound? ---"
ls -l /sys/bus/platform/devices/18070000.consys/driver 2>&1
ls -l /sys/bus/platform/devices/180f0000.wifi/driver 2>&1
echo "=== nodes ==="
ls -l /dev/stpwmt /dev/wmtWifi /dev/wmtdetect 2>&1
