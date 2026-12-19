#!/bin/sh
# v168-win-daemon-test.sh -- 真实室外定位测试，走"规范驱动 + 桌面栈"这条路：
#   /dev/gnss0 (gnss-mtk-connsys，Round 89 规范化版)
#     -> v168-gnssd (mnld-lite serve)  -> /run/v168-gnss.sock (GeoClue) + /dev/ttyGNSS0
#     -> gpsd (NMEA0183)  -> gpspipe -w 的 TPV
#
# 用法（手机上，后台跑）：
#   GRACE=300 WIN=420 setsid nohup /opt/armhf/v168-win-daemon-test.sh \
#        >/var/lib/v168-gps/win-daemon.out 2>&1 &
# GRACE = 人走到窗口的宽限秒数；WIN = 测量秒数。
#
# 关键设计（第 2 版，来自 2026-10-16 第一趟现场的经验）：
#   * **宽限结束时才重启 GNSS 栈**。第一趟是"室内先启动、再带到窗口"，接收机把
#     位置解算到了正确地点却始终是 status V（未定位），而 R87 那次成功是在窗口
#     才对 DSP 冷启动。所以这里在宽限结束（人已就位）时才 restart，让 DSP 在
#     晴空下重新搜索。
#   * 采集只 wait 那两个 timeout 子进程（第 1 版用裸 wait，把守卫刷新子进程也等上
#     了，结论要等 38 分钟才落盘）。
#   * 记录 daemon 的 NRestarts 前后差值：中途若自行退出，日志里能直接看到。
set -u

GRACE=${GRACE:-300}
WIN=${WIN:-420}
OUT=/var/lib/v168-gps
STAY=/run/v168-stay
TS=$(date -u +%H%M%S)
BASE=$OUT/win-daemon-$TS
NMEA=$BASE-nmea.log
TPV=$BASE-tpv.json
DT=$BASE-dtrace.log
SUM=$BASE-verdict.log
DCTL=/sys/kernel/debug/dynamic_debug/control

mkdir -p "$OUT"
log() { echo "[$(date -u +%H:%M:%S)] $*" | tee -a "$SUM"; }

# 会话续命：整个测试期间每 20 s 刷一次守卫，再多留一会儿（拔线后靠它保住 Linux）
( i=0; n=$(( (GRACE + WIN) / 20 + 120 )); while [ "$i" -lt "$n" ]; do touch "$STAY"; sleep 20; i=$((i+1)); done ) &
KEEP=$!

log "START grace=${GRACE}s win=${WIN}s pid=$$"
log "driver     : $(md5sum /lib/modules/7.0.10/gnss-mtk-connsys.ko 2>/dev/null | cut -d' ' -f1)"
log "daemon     : $(md5sum /opt/armhf/mnld-lite 2>/dev/null | cut -d' ' -f1)"
log "kernel     : $(uname -r)  clock=$(date -u '+%F %T')"
log "等待宽限 ${GRACE}s —— 请此刻走到窗口/室外，把手机举向能看见大片天空的方向，保持基本静止"

sleep "$GRACE"

# 人已就位：现在才给 DSP 冷启动（这是与第一趟最大的区别）
log "宽限结束：在窗口位置重启 GNSS 栈（DSP 重新冷启动）"
NR0=$(systemctl show -p NRestarts --value v168-gnssd)
systemctl restart v168-gnssd
sleep 25
systemctl restart gpsd
sleep 5
log "services   : gnssd=$(systemctl is-active v168-gnssd) gpsd=$(systemctl is-active gpsd) restarts_before=${NR0}"
log "nmea 4s    : $(timeout 4 socat -u UNIX-CONNECT:/run/v168-gnss.sock - 2>/dev/null | grep -ac GNGGA) GGA"

# 开头抓 10 s dynamic debug 追踪：证明规范驱动的追踪机制在真实运行里可用
if [ -w "$DCTL" ]; then
	echo "file mtk-connsys.c +p" > "$DCTL" 2>/dev/null
	sleep 10
	dmesg | grep -a "gnss " | tail -14 > "$DT" 2>/dev/null
	echo "file mtk-connsys.c -p" > "$DCTL" 2>/dev/null
	log "dtrace     : $(grep -ac 'RX' "$DT" 2>/dev/null) 条 RX 记录 -> $DT"
fi

log "开始测量 ${WIN}s"
timeout "$WIN" socat -u UNIX-CONNECT:/run/v168-gnss.sock - > "$NMEA" 2>/dev/null &
P1=$!
timeout "$WIN" gpspipe -w > "$TPV" 2>/dev/null &
P2=$!
wait "$P1" "$P2"

NR1=$(systemctl show -p NRestarts --value v168-gnssd)
log "---- 采集结果（daemon restarts: ${NR0} -> ${NR1}，变了说明中途自行退出过）----"
log "nmea_lines=$(wc -l < "$NMEA" 2>/dev/null) tpv_lines=$(wc -l < "$TPV" 2>/dev/null)"

# GGA：质量位非 0 = 真实定位
awk -F',' '
/^\$..GGA/ {
	q = $7 + 0; if (q > maxq) maxq = q;
	if (q > 0) { ok++; if (!first) { first = $2; flat = $3; flon = $5; falt = $9 } ; last = $2 }
}
END {
	printf "gt_quality=ok:%d max:%d first_t:%s first_pos:%s,%s alt:%s last_t:%s\n",
	       ok + 0, maxq + 0, first, flat, flon, falt, last
}' "$NMEA" 2>/dev/null | while read -r l; do log "$l"; done

# GSA：定位模式与 DOP（几何好坏的直接指标）
awk -F',' '
/GSA/ { if ($2 == "A") f++; if ($16 + 0 > pdop) pdop = $16 + 0; if ($17 + 0 > hdop) hdop = $17 + 0 }
END { printf "gsa: fix_mode_A=%d max_pdop=%.1f max_hdop=%.1f\n", f + 0, pdop + 0, hdop + 0 }' \
	"$NMEA" 2>/dev/null | while read -r l; do log "$l"; done

# GSV：视野卫星数与最大 CN0
awk -F',' '
/GSV/ {
	v = $4 + 0; if (v > maxv) maxv = v;
	for (i = 8; i <= NF; i += 4) { c = $i + 0; if (c > maxc) maxc = c }
}
END { printf "gsv: sats_in_view_max=%d max_cn0=%.1f\n", maxv + 0, maxc + 0 }' \
	"$NMEA" 2>/dev/null | while read -r l; do log "$l"; done

# gpsd 侧：mode 0/1 无位置；2/3 = 有定位（2D/3D）
log "tpv_modes: $(grep -ao '"mode":[0-9]' "$TPV" 2>/dev/null | sort | uniq -c | tr '\n' ' ')"
POS=$(grep -a '"mode":[23]' "$TPV" 2>/dev/null | grep -a '"lat"' | head -1)
if [ -n "$POS" ]; then
	log "REAL_FIX_GPSD $POS"
else
	log "REAL_FIX_GPSD none（未定位；对照：只有 mode:0/1）"
fi
# 位置解算到正确地点但未判定的情况（第一趟就是这种）
log "example_rmc: $(grep -a '^\$..RMC' "$NMEA" 2>/dev/null | tail -1)"
log "last_gga   : $(grep -a '^\$..GGA' "$NMEA" 2>/dev/null | tail -1)"
log "END"
