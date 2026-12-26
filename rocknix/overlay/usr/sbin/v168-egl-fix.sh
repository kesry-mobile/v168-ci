#!/bin/sh
# V168：探测这台机器的 EGL 配置（结果进 /run/v168-eglprobe.txt 和 cache 日志，用来核对原因）。
# 修补库本身由设备 quirk（001-device_config）直接从第一次启动就挂上，不依赖这个服务的判断时机。
LOG=/run/v168-eglprobe.txt
CTX=/run/v168-eglprobe-context.txt

RUN=
WD=
i=0
while [ "$i" -lt 45 ]; do
	for d in "${XDG_RUNTIME_DIR:-}" /run/0-runtime-dir /var/run/0-runtime-dir /run/user/0 /run/user/1000; do
		if [ -n "$d" ] && [ -S "$d/wayland-1" ]; then
			RUN=$d
			WD=wayland-1
			break 2
		fi
	done
	for s in /run/*/wayland-1 /run/*/*/wayland-1; do
		if [ -S "$s" ]; then
			RUN=$(dirname "$s")
			WD=$(basename "$s")
			break 2
		fi
	done
	i=$((i + 1))
	sleep 1
done

{
	echo "--- essway status ---"
	systemctl is-active essway.service 2>&1
	systemctl show essway.service -p NRestarts -p ExecMainPID -p Environment 2>&1
	echo "--- sway env ---"
	for p in $(pgrep -x sway 2>/dev/null); do
		tr '\0' '\n' < /proc/$p/environ 2>/dev/null | grep -E '^(XDG_RUNTIME_DIR|WAYLAND_DISPLAY|WLR_|LIBGL|EGL_|MESA_)' | sort
	done
	echo "--- swaymsg get_outputs (first 1200 bytes) ---"
	if [ -n "$RUN" ]; then
		SWAYSOCK="$RUN/sway-ipc.0.sock" timeout 5 /usr/bin/swaymsg -t get_outputs 2>&1 | head -c 1200
		echo
	fi
} >"$CTX" 2>&1

if [ -z "$RUN" ]; then
	echo "v168-egl-fix: wayland socket not found, cannot probe EGL" >/dev/kmsg
	exit 0
fi

i=0
while [ "$i" -lt 5 ]; do
	if XDG_RUNTIME_DIR="$RUN" WAYLAND_DISPLAY="$WD" MESA_GLES_VERSION_OVERRIDE=3.1 /usr/sbin/v168-eglprobe >"$LOG" 2>&1; then
		break
	fi
	i=$((i + 1))
	sleep 2
done

# 把探测程序和垫片的消息摘要写进内核日志（cache 日志也会收）
grep -E '^(EXACT|RELAXED [0-9]|GLES context|GL_RENDERER|wayland:|EGL version:)' "$LOG" 2>/dev/null | while read -r l; do
	echo "v168-eglprobe: $l" >/dev/kmsg
done
exit 0
