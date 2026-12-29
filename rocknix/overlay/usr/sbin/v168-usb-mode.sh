#!/bin/sh
# V168 USB 角色管理（ROCKNIX）
#
# 行为：
#   - 默认设备模式（device）。内核 usb-conn-gpio 按 micro-B 的 ID 脚自动判断角色：
#     没插 OTG 适配器（ID 高）-> device（充电/连电脑）；插 OTG 适配器（ID 低）-> host，
#     同时由该驱动打开 NCP1854 的 5V 升压。切换由 ID 脚中断事件驱动，不轮询硬件开关角色；
#     但用户态每隔 1 秒核对一次 id_level 与实际角色，连续 3 秒不一致（内核缓存漂移）时
#     向角色开关写一次期望值自纠（实测修正卡在 host 的充电场景，避免越充越少）。
#   - 设置里手动开启「USB OTG 模式」：写内核参数 force_role=host，强制主机角色并输出 5V；
#     关闭写 auto。手动模式用于「普通设备（不触发 OTG ID）需要供电」的场景。
#   - 手动 OTG 模式下，OTG 适配器被拔下（id_level 0->1）或 USB 设备 remove 后 2 秒内没有
#     新设备重新枚举时，自动退出手动 OTG 模式回到 auto/device。
#
# 与 EmulationStation 的接口（ES 只读写这两个文件，不直接碰 sysfs）：
#   /run/v168-usb-otg       当前状态：1 = 手动 OTG 模式（输出 5V），0 = 自动/设备模式
#   /run/v168-usb-otg-req   ES 写入请求：on / off；本脚本消费后删除
#   /run/v168-usb-add-seq   udev 记录的 USB 设备 add 累计次数
#   /run/v168-usb-remove-seq udev 记录的 USB 设备 remove 累计次数
#
# 内核接口：
#   /sys/module/usb_conn_gpio/parameters/force_role   auto | host | device
#   /sys/module/usb_conn_gpio/parameters/id_level     只读诊断（1 = 普通线/设备，0 = OTG 适配器）
#
# 注意：旧版本（RNDIS 网络 + CDC-ACM 串口 + v168-usb-role-guard）留在 /storage 里的
# 服务和自启脚本会在启动时清掉，避免它们继续跑（只删已知名字的单元/脚本，不动用户数据）。

CFG=/storage/.config/v168-usb-otg
STATE=/run/v168-usb-otg
REQ=/run/v168-usb-otg-req
ADDSEQ=/run/v168-usb-add-seq
REMSEQ=/run/v168-usb-remove-seq

log() { echo "v168-usb-mode: $*" > /dev/kmsg 2>/dev/null; }

find_force_role() {
	for p in /sys/module/usb_conn_gpio/parameters/force_role \
		 /sys/module/usb-conn-gpio/parameters/force_role; do
		[ -w "$p" ] && { echo "$p"; return 0; }
	done
	for p in /sys/module/*/parameters/force_role; do
		[ -w "$p" ] && { echo "$p"; return 0; }
	done
	return 1
}

FORCE=$(find_force_role)
IDF=""
for p in /sys/module/usb_conn_gpio/parameters/id_level /sys/module/*/parameters/id_level; do
	[ -r "$p" ] && { IDF="$p"; break; }
done

id_level() {
	[ -n "$IDF" ] && cat "$IDF" 2>/dev/null || echo ""
}

set_role_file() { # $1 = host|device，旧内核没有 force_role 时的退路（没有 5V 升压）
	for rp in /sys/class/usb_role/*/role; do
		[ -f "$rp" ] && echo "$1" > "$rp" 2>/dev/null
	done
}

apply_manual() {
	if [ -n "$FORCE" ]; then
		echo host > "$FORCE" 2>/dev/null
	else
		set_role_file host
	fi
}

apply_auto() {
	if [ -n "$FORCE" ]; then
		echo auto > "$FORCE" 2>/dev/null
	else
		set_role_file device
	fi
}

write_state() { # $1 = 1|0
	echo "$1" > "$STATE" 2>/dev/null
	echo "$1" > "$CFG" 2>/dev/null
}

# MUSB 从 host 切回 device 后，旧的 1-1 sysfs 目录有时不会被 USB core 自动删掉（僵尸节点）。
# 判断“真实存在的 USB 设备”要看它还绑定着 usb 设备驱动（driver 软链存在）。
cleanup_stale_host_usb() {
	cur_role=$(cat /sys/class/usb_role/*/role 2>/dev/null | head -1)
	# 只在当前已切回 device 时清理残留 host 设备；仍是 host 时绝不动在线设备
	[ "$cur_role" = "device" ] || return 0
	for d in /sys/bus/usb/devices/*-*; do
		[ -e "$d" ] || continue
		case "${d##*/}" in *:*) continue ;; esac
		if [ -e "$d/driver" ]; then
			name=${d##*/}
			echo "$name" > /sys/bus/usb/drivers/usb/unbind 2>/dev/null
		fi
	done
}

# 退出手动 OTG 回 auto（force_role=auto，按 ID 脚自动切角色），并清掉 host 残留设备
leave_manual() {
	MANUAL=0
	apply_auto
	write_state 0
	sleep 1
	cleanup_stale_host_usb
}

cleanup_legacy() {
	for u in v168-rndis.service v168-usb-role-guard.service v168-usb-setup.service v168-serial-getty.service; do
		rm -f "/storage/.config/system.d/$u" 2>/dev/null
		rm -f /storage/.config/system.d/*.wants/"$u" 2>/dev/null
		rm -f "/storage/.config/systemd/system/$u" 2>/dev/null
		rm -f /storage/.config/systemd/system/*.wants/"$u" 2>/dev/null
	done
	rm -f /storage/.config/autostart/v168-usb-setup /storage/.config/autostart/v168-serial-getty \
		/storage/.config/autostart/v168-usb-network /storage/.config/autostart/v168-usb-role-guard 2>/dev/null
	if [ -d /storage/.config/system.d ] || [ -d /storage/.config/systemd/system ]; then
		timeout 5 systemctl daemon-reload >/dev/null 2>&1 || true
		timeout 5 systemctl stop --no-block v168-rndis.service v168-usb-role-guard.service \
			v168-usb-setup.service v168-serial-getty.service >/dev/null 2>&1 || true
	fi
	# 旧版本留下的 USB gadget（configfs）：只解绑 UDC、删软链，绝不 rmdir（ttyGS 被占用时 rmdir 会卡死）
	for g in /sys/kernel/config/usb_gadget/*; do
		[ -d "$g" ] || continue
		echo "" > "$g/UDC" 2>/dev/null
		for l in "$g"/os_desc/* "$g"/configs/*/*; do
			[ -L "$l" ] && rm -f "$l" 2>/dev/null
		done
	done
}

# udev 在 USB 设备插入/拔出时调用：只累加计数（分开两个文件，避免 add/remove 互相覆盖丢事件）
bump_seq() {
	f=$1
	s=0
	[ -f "$f" ] && s=$(cat "$f" 2>/dev/null || echo 0)
	case "$s" in ''|*[!0-9]*) s=0 ;; esac
	echo $((s + 1)) > "$f.tmp" 2>/dev/null && mv -f "$f.tmp" "$f" 2>/dev/null
}

case "$1" in
	usb-add)    bump_seq "$ADDSEQ"; exit 0 ;;
	usb-remove) bump_seq "$REMSEQ"; exit 0 ;;
esac

cleanup_legacy

MANUAL=0
[ -f "$CFG" ] && MANUAL=$(cat "$CFG" 2>/dev/null)
case "$MANUAL" in 1) MANUAL=1 ;; *) MANUAL=0 ;; esac

if [ "$MANUAL" = "1" ]; then
	apply_manual
else
	apply_auto
fi
echo "$MANUAL" > "$STATE" 2>/dev/null
rm -f "$REQ" 2>/dev/null
LAST_ID=$(id_level)
LAST_REM=0; [ -f "$REMSEQ" ] && LAST_REM=$(cat "$REMSEQ" 2>/dev/null || echo 0)
LAST_ADD=0; [ -f "$ADDSEQ" ] && LAST_ADD=$(cat "$ADDSEQ" 2>/dev/null || echo 0)
PREV_ROLE=$(cat /sys/class/usb_role/*/role 2>/dev/null | head -1)
MISMATCH=0
TICK=0
log "started manual=$MANUAL force_role=$(cat "$FORCE" 2>/dev/null) role=$PREV_ROLE id_level=$LAST_ID"

while true; do
	if [ -f "$REQ" ]; then
		req=$(cat "$REQ" 2>/dev/null)
		rm -f "$REQ" 2>/dev/null
		case "$req" in
			on)
				if [ "$MANUAL" != "1" ]; then
					MANUAL=1
					apply_manual
					write_state 1
					log "manual OTG on (host + 5V)"
				fi
				;;
			off)
				if [ "$MANUAL" = "1" ]; then
					MANUAL=0
					apply_auto
					write_state 0
					sleep 1
					cleanup_stale_host_usb
					log "manual OTG off (auto)"
				fi
				;;
		esac
		LAST_ID=$(id_level)
	fi

	CUR_ID=$(id_level)
	CUR_REM=$(cat "$REMSEQ" 2>/dev/null || echo 0)
	case "$CUR_REM" in ''|*[!0-9]*) CUR_REM=0 ;; esac

	if [ "$MANUAL" = "1" ]; then
		MISMATCH=0
		# 1) OTG 适配器被拔下（ID 脚电平从 0 变 1）：立即退出手动模式回 auto/device。
		#    普通非 OTG 线手动模式本来就是 id_level=1，不会发生 0->1 跳变，不受影响。
		if [ "$LAST_ID" = "0" ] && [ "$CUR_ID" = "1" ]; then
			leave_manual
			LAST_ID=$(id_level)
			log "OTG adapter removed (id_level 0->1) -> manual OTG off (auto)"
		# 2) udev 收到 USB 设备 remove：等 2 秒看有没有新设备重新枚举（ADDSEQ 增加）。
		#    没有新设备插入（不是残留 sysfs 目录）就退出手动 OTG 回 auto/device。
		elif [ "$CUR_REM" != "$LAST_REM" ]; then
			add_at_rem=$(cat "$ADDSEQ" 2>/dev/null || echo 0)
			sleep 2
			cur_add=$(cat "$ADDSEQ" 2>/dev/null || echo 0)
			if [ "$cur_add" = "$add_at_rem" ]; then
				leave_manual
				LAST_ID=$(id_level)
				log "USB device removed (no re-enumeration) -> manual OTG off (auto)"
			fi
			LAST_REM=$(cat "$REMSEQ" 2>/dev/null || echo 0)
		fi
	else
		ROLE_NOW=$(cat /sys/class/usb_role/*/role 2>/dev/null | head -1)
		# 每 5 秒确认一次 force_role 处于 auto（防手动测试残留或外部写入导致与 manual=0 不同步）
		TICK=$((TICK + 1))
		if [ -n "$FORCE" ] && [ $((TICK % 5)) -eq 0 ]; then
			FR_NOW=$(cat "$FORCE" 2>/dev/null)
			if [ "$FR_NOW" != "auto" ]; then
				echo auto > "$FORCE" 2>/dev/null
				log "force_role drifted to '$FR_NOW' while manual=0 -> restored to auto"
			fi
		fi

		# id_level -> 期望角色（本驱动无 vbus-gpiod，auto 下 vbus=id，故 1=device、0=host）
		WANT_ROLE=""
		[ "$CUR_ID" = "0" ] && WANT_ROLE="host"
		[ "$CUR_ID" = "1" ] && WANT_ROLE="device"

		if [ -n "$WANT_ROLE" ] && [ "$ROLE_NOW" != "$WANT_ROLE" ]; then
			# 连续 3 秒不一致才纠正，避开正常插拔 20ms 去抖与 host 锁存的几百毫秒窗口
			MISMATCH=$((MISMATCH + 1))
			if [ "$MISMATCH" -ge 3 ]; then
				log "role mismatch for ${MISMATCH}s (actual=$ROLE_NOW want=$WANT_ROLE id=$CUR_ID) -> re-assert $WANT_ROLE"
				set_role_file "$WANT_ROLE"
				if [ "$WANT_ROLE" = "device" ]; then
					sleep 1
					cleanup_stale_host_usb
				fi
				MISMATCH=0
				ROLE_NOW=$(cat /sys/class/usb_role/*/role 2>/dev/null | head -1)
			fi
		else
			MISMATCH=0
		fi
		# auto 模式下从 host 切回 device（OTG 适配器拔出）时，顺手清掉残留 host 设备节点
		if [ "$PREV_ROLE" = "host" ] && [ "$ROLE_NOW" = "device" ]; then
			cleanup_stale_host_usb
		fi
		PREV_ROLE=$ROLE_NOW
	fi
	LAST_ID=$CUR_ID
	[ -n "$CUR_REM" ] && LAST_REM=$CUR_REM
	sleep 1
done
