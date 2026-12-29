#!/bin/sh
# V168 USB 角色管理（ROCKNIX）
#
# 行为：
#   - 默认设备模式（device）。内核 usb-conn-gpio 按 micro-B 的 ID 脚自动判断角色：
#     没插 OTG 适配器（ID 高）-> device（充电/连电脑）；插 OTG 适配器（ID 低）-> host，
#     同时由该驱动打开 NCP1854 的 5V 升压。切换由 ID 脚中断事件驱动，不轮询。
#   - 设置里手动开启「USB OTG 模式」：写内核参数 force_role=host，强制主机角色并输出 5V；
#     关闭写 auto。手动模式用于「普通设备（不触发 OTG ID）需要供电」的场景。
#   - 手动 OTG 模式下，USB 设备拔出（udev 的 remove 事件，且 /sys/bus/usb/devices 里已无
#     设备）时自动退出 OTG 模式，回到 device/auto。
#
# 与 EmulationStation 的接口（ES 只读写这两个文件，不直接碰 sysfs）：
#   /run/v168-usb-otg       当前状态：1 = 手动 OTG 模式（输出 5V），0 = 自动/设备模式
#   /run/v168-usb-otg-req   ES 写入请求：on / off；本脚本消费后删除
#   /run/v168-usb-dev-event udev 写入的 USB 设备插拔事件：add / remove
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
EVT=/run/v168-usb-dev-event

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

usb_devices_present() {
	# 除 root hub（usb1）以外的设备名形如 1-1、1-1.2；接口名带冒号（1-1:1.0），不算
	for d in /sys/bus/usb/devices/*-*; do
		[ -e "$d" ] || continue
		case "${d##*/}" in *:*) continue ;; esac
		return 0
	done
	return 1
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

# udev 在 USB 设备插入/拔出时调用：只记事件，主循环处理（不要在 udev 里做耗时操作）
case "$1" in
	usb-add)    echo add > "$EVT" 2>/dev/null; exit 0 ;;
	usb-remove) echo remove > "$EVT" 2>/dev/null; exit 0 ;;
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
rm -f "$REQ" "$EVT" 2>/dev/null
log "started manual=$MANUAL force_role=$(cat "$FORCE" 2>/dev/null) role=$(cat /sys/class/usb_role/*/role 2>/dev/null | tr '\n' ' ') id_level=$(cat /sys/module/usb_conn_gpio/parameters/id_level 2>/dev/null)"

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
					log "manual OTG off (auto)"
				fi
				;;
		esac
	fi
	if [ -f "$EVT" ]; then
		ev=$(cat "$EVT" 2>/dev/null)
		rm -f "$EVT" 2>/dev/null
		if [ "$MANUAL" = "1" ] && [ "$ev" = "remove" ]; then
			# udev 的 remove 事件可能早于 sysfs 条目消失，稍等再确认
			sleep 1
			if ! usb_devices_present; then
				MANUAL=0
				apply_auto
				write_state 0
				log "USB device removed -> manual OTG off (auto)"
			fi
		fi
	fi
	sleep 1
done
