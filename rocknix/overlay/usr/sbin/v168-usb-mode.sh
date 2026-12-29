#!/bin/sh
# V168 USB OTG 模式管理（ROCKNIX）——「默认自动识别 + 手动开关」模型
#
# 规则（与设置页唯一开关一一对应）：
#   开关 = 关（默认，/run/v168-usb-otg = 0）：自动模式 force_role=auto。
#       平时/插普通充电线（ID 高）为 device 充电；插 OTG 适配器（ID 低）内核自动切 host 开 5V，不弹窗。
#   开关 = 开（手动强制 OTG，/run/v168-usb-otg = 1）：force_role=host，强制主机并输出 5V（弹 5V 确认后下发）。
#       ★ 手动打开后绝不自动退出：后台只做纠正保持 host，绝不把开关自己写回 0。
#   手动把开关拨回关：写 off 请求 → 立刻回 force_role=auto（/run/v168-usb-otg = 0）。
#
# 状态同步（防页面重进读到旧值/空值）：
#   /run/v168-usb-otg 是当前真实模式（0 或 1，只在启动和用户请求改变时写，不每周期覆写）。
#   /run/v168-usb-otg-req 是请求（on/off），脚本 0.2 秒轮询消费；用户请求落盘前由脚本原子替换状态文件。
#   /storage/.config/v168-usb-otg 持久保存用户选择（开机恢复）。

CFG=/storage/.config/v168-usb-otg
STATE=/run/v168-usb-otg
REQ=/run/v168-usb-otg-req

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

set_role_file() { # $1 = host|device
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

write_state() { # $1 = 1|0 —— 原子替换，ES 不会读到半截空文件
	printf '%s\n' "$1" > "$STATE.tmp" 2>/dev/null && mv -f "$STATE.tmp" "$STATE" 2>/dev/null
	printf '%s\n' "$1" > "$CFG.tmp" 2>/dev/null && mv -f "$CFG.tmp" "$CFG" 2>/dev/null
}

# 只在角色已为 device 时清理 host 残留节点（避免 MUSB 切换后残留僵尸 js0 / 1-1 绑定）
cleanup_stale_host_usb() {
	cur_role=$(cat /sys/class/usb_role/*/role 2>/dev/null | head -1)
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
	# 只解绑 UDC、删软链，绝不 rmdir（ttyGS 被占用时 rmdir 会卡死）
	for g in /sys/kernel/config/usb_gadget/*; do
		[ -d "$g" ] || continue
		echo "" > "$g/UDC" 2>/dev/null
		for l in "$g"/os_desc/* "$g"/configs/*/*; do
			[ -L "$l" ] && rm -f "$l" 2>/dev/null
		done
	done
}

# udev 旧规则兼容入口（保留空处理，避免旧 udev 规则调用时报错）
case "$1" in
	usb-add|usb-remove) exit 0 ;;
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
write_state "$MANUAL"
rm -f "$REQ" 2>/dev/null

PREV_ROLE=$(cat /sys/class/usb_role/*/role 2>/dev/null | head -1)
MISMATCH=0
TICK=0
log "started manual=$MANUAL force_role=$(cat "$FORCE" 2>/dev/null) role=$PREV_ROLE id_level=$(id_level)"

while true; do
	if [ -f "$REQ" ]; then
		req=$(cat "$REQ" 2>/dev/null)
		rm -f "$REQ" 2>/dev/null
		case "$req" in
			on)
				MANUAL=1
				apply_manual
				write_state 1
				MISMATCH=0
				log "manual OTG turned ON (host + 5V)"
				;;
			off)
				MANUAL=0
				apply_auto
				write_state 0
				MISMATCH=0
				sleep 0.4
				cleanup_stale_host_usb
				log "manual OTG turned OFF -> auto"
				;;
		esac
	fi

	TICK=$((TICK + 1))
	CUR_ID=$(id_level)

	if [ "$MANUAL" = "1" ]; then
		# 手动模式：只负责保持 host（绝不自动把开关改回 0）
		if [ $((TICK % 10)) -eq 0 ]; then
			FR_NOW=$(cat "$FORCE" 2>/dev/null)
			if [ -n "$FORCE" ] && [ "$FR_NOW" != "host" ]; then
				echo host > "$FORCE" 2>/dev/null
				log "manual mode: force_role was '$FR_NOW', re-asserted host"
			fi
			ROLE_NOW=$(cat /sys/class/usb_role/*/role 2>/dev/null | head -1)
			[ "$ROLE_NOW" != "host" ] && set_role_file host
		fi
	else
		# auto 模式：核对 force_role=auto 与实际角色（防内核缓存漂移卡 host）
		if [ -n "$FORCE" ] && [ $((TICK % 10)) -eq 0 ]; then
			FR_NOW=$(cat "$FORCE" 2>/dev/null)
			if [ "$FR_NOW" != "auto" ]; then
				echo auto > "$FORCE" 2>/dev/null
			fi
		fi

		ROLE_NOW=$(cat /sys/class/usb_role/*/role 2>/dev/null | head -1)
		WANT_ROLE=""
		[ "$CUR_ID" = "0" ] && WANT_ROLE="host"
		[ "$CUR_ID" = "1" ] && WANT_ROLE="device"

		if [ -n "$WANT_ROLE" ] && [ "$ROLE_NOW" != "$WANT_ROLE" ]; then
			# 连续约 3 秒不一致再纠正（避开正常插拔去抖与 host 锁存窗口）
			MISMATCH=$((MISMATCH + 1))
			if [ "$MISMATCH" -ge 15 ]; then
				log "auto role mismatch (actual=$ROLE_NOW want=$WANT_ROLE id=$CUR_ID) -> re-assert $WANT_ROLE"
				set_role_file "$WANT_ROLE"
				[ "$WANT_ROLE" = "device" ] && { sleep 0.5; cleanup_stale_host_usb; }
				MISMATCH=0
				ROLE_NOW=$(cat /sys/class/usb_role/*/role 2>/dev/null | head -1)
			fi
		else
			MISMATCH=0
		fi

		if [ "$PREV_ROLE" = "host" ] && [ "$ROLE_NOW" = "device" ]; then
			cleanup_stale_host_usb
		fi
		PREV_ROLE=$ROLE_NOW
	fi

	sleep 0.2
done
