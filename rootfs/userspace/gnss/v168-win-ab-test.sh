#!/bin/sh
# v168-win-ab-test.sh -- 一趟现场，同一位置做 A/B 对照：
#   A: R87 那套探针（mnld-lite-proxy，直接驱动库）          180 s
#   B: daemon（mnld-lite serve -> socket/pty -> gpsd TPV）  300 s
#
# 目的：区分"此刻此地的天空不允许定位"与"我们某条路径退化了"。
# 顺序上 A 在前，顺带把 DSP 的 almanac/星历预热，对 B 有利（我们要的是 B 成功）。
#
# 用法（手机后台）：
#   GRACE=180 A=180 B=300 setsid nohup /opt/armhf/v168-win-ab-test.sh \
#        >/var/lib/v168-gps/win-ab.out 2>&1 &
set -u

GRACE=${GRACE:-180}
A=${A:-180}
B=${B:-300}
OUT=/var/lib/v168-gps
STAY=/run/v168-stay
TS=$(date -u +%H%M%S)
BASE=$OUT/win-ab-$TS
APRE=$BASE-A-probe.log
BNMEA=$BASE-B-nmea.log
BTPV=$BASE-B-tpv.json
SUM=$BASE-verdict.log

mkdir -p "$OUT"
log() { echo "[$(date -u +%H:%M:%S)] $*" | tee -a "$SUM"; }

( i=0; n=$(( (GRACE + A + B) / 20 + 120 )); while [ "$i" -lt "$n" ]; do touch "$STAY"; sleep 20; i=$((i+1)); done ) &

log "START grace=${GRACE}s A=${A}s B=${B}s pid=$$"
log "driver  : $(md5sum /lib/modules/7.0.10/gnss-mtk-connsys.ko 2>/dev/null | cut -d' ' -f1)"
log "probe   : $(md5sum /opt/armhf/mnld-lite-proxy 2>/dev/null | cut -d' ' -f1)"
log "daemon  : $(md5sum /opt/armhf/mnld-lite 2>/dev/null | cut -d' ' -f1)"
log "等待宽限 ${GRACE}s —— 现在走到窗口/室外，举高，尽量别动（星历解码需要连续跟踪）"
sleep "$GRACE"

# ---------------- A: R87 probe ----------------
log "=== A: R87 探针（直接驱动库）${A}s ==="
systemctl stop gpsd v168-gnssd
sleep 2
PATH=/opt/armhf:$PATH \
LD_LIBRARY_PATH=/opt/armhf \
LD_PRELOAD=/opt/armhf/libsoftfpmath.so:/opt/armhf/libbionicthr.so:/opt/armhf/libbionicshim.so \
timeout $((A + 25)) /opt/armhf/mnld-lite-proxy proxy "$A" 0xfe > "$APRE" 2>&1
log "A REAL_FIX 行数 : $(grep -ac 'REAL_FIX' "$APRE" 2>/dev/null)"
log "A RESULT        : $(grep -a '^RESULT' "$APRE" 2>/dev/null | tail -1)"
log "A GGA 质量分布  : $(grep -a GNGGA "$APRE" | sed 's/^NMEA-PORT //' | awk -F, '{print $7}' | sort | uniq -c | tr '\n' ' ')"
log "A GSA 类型分布  : $(grep -a GSA "$APRE" | awk -F, '{print $3}' | sort | uniq -c | tr '\n' ' ')"
log "A 星数/CN0      : $(grep -a GSV "$APRE" | awk -F, '{v=$4+0; if(v>mx)mx=v; for(i=8;i<=NF;i+=4){c=$i+0; if(c>mc)mc=c}} END{printf "sats=%d cn0=%.1f", mx+0, mc+0}')"
log "A 最后一条 GGA  : $(grep -a GNGGA "$APRE" | sed 's/^NMEA-PORT //' | tail -1)"

# ---------------- B: the daemon ----------------
log "=== B: daemon（规范驱动 + 桌面栈）${B}s ==="
systemctl start v168-gnssd
sleep 28
systemctl restart gpsd
sleep 5
log "B services      : gnssd=$(systemctl is-active v168-gnssd) gpsd=$(systemctl is-active gpsd) nmea4s=$(timeout 4 socat -u UNIX-CONNECT:/run/v168-gnss.sock - 2>/dev/null | grep -ac GNGGA) GGA"
NR0=$(systemctl show -p NRestarts --value v168-gnssd)
timeout "$B" socat -u UNIX-CONNECT:/run/v168-gnss.sock - > "$BNMEA" 2>/dev/null &
P1=$!
timeout "$B" gpspipe -w > "$BTPV" 2>/dev/null &
P2=$!
wait "$P1" "$P2"
NR1=$(systemctl show -p NRestarts --value v168-gnssd)
log "B daemon 重启次数: ${NR0} -> ${NR1}"
log "B GGA 质量分布  : $(grep -a GNGGA "$BNMEA" | awk -F, '{print $7}' | sort | uniq -c | tr '\n' ' ')"
log "B GSA 类型分布  : $(grep -a GSA "$BNMEA" | cut -d, -f3 | sort | uniq -c | tr '\n' ' ')"
log "B 最后一条 GSA  : $(grep -a GPGSA "$BNMEA" | tail -1)"
log "B 星数/CN0      : $(grep -a GSV "$BNMEA" | awk -F, '{v=$4+0; if(v>mx)mx=v; for(i=8;i<=NF;i+=4){c=$i+0; if(c>mc)mc=c}} END{printf "sats=%d cn0=%.1f", mx+0, mc+0}')"
log "B tpv_modes     : $(grep -ao '"mode":[0-9]' "$BTPV" 2>/dev/null | sort | uniq -c | tr '\n' ' ')"
log "B gpsd 定位 TPV : $(grep -a '"mode":[23]' "$BTPV" 2>/dev/null | grep -a '"lat"' | head -1)"
log "B 最后一条 GGA  : $(grep -a GNGGA "$BNMEA" | tail -1)"

V=$(grep -ac 'REAL_FIX' "$APRE" 2>/dev/null)
W=$(grep -ac '"lat"' "$BTPV" 2>/dev/null)
log "VERDICT win-ab A_real_fix_lines=${V} B_gpsd_position_lines=${W}"
log "END"
