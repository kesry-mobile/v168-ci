#!/bin/sh
# V168：EmulationStation 向 EGL 要的图形配置在这台机器上找不到（Couldn't find matching EGL config），
# 而 sway 用同一个 GPU（panfrost）是正常的。这里等 sway 起来后用 v168-eglprobe 查清楚是哪一项要求不满足；
# 如果只是某几项要求的问题（原条件找不到、放宽后能找到），就让 EmulationStation 通过垫片库
# /usr/lib/libv168-eglshim.so.1 加载 EGL —— 它在原条件找不到配置时会自动放宽这几项。图形仍然由 GPU 画。
# ROCKNIX 的 Wayland socket 在 /var/run/0-runtime-dir（见 /etc/profile.d/04-sway.conf），不是 /run/user/0。
LOG=/run/v168-eglprobe.txt
CTX=/run/v168-eglprobe-context.txt

find_socket() {
	for d in "${XDG_RUNTIME_DIR:-}" /run/0-runtime-dir /var/run/0-runtime-dir /run/user/0 /run/user/1000; do
		if [ -n "$d" ] && [ -S "$d/wayland-1" ]; then
			echo "$d/wayland-1"
			return 0
		fi
	done
	for s in /run/*/wayland-1 /run/*/*/wayland-1 /tmp/wayland-1; do
		if [ -S "$s" ]; then
			echo "$s"
			return 0
		fi
	done
	return 1
}

RUN=
WD=
i=0
while [ "$i" -lt 45 ]; do
	SOCK=$(find_socket)
	if [ -n "$SOCK" ]; then
		RUN=$(dirname "$SOCK")
		WD=$(basename "$SOCK")
		break
	fi
	i=$((i + 1))
	sleep 1
done

{
	echo "--- essway unit ---"
	systemctl cat essway.service 2>&1
	echo "--- essway drop-ins in /run ---"
	ls -la /run/systemd/system/essway.service.d/ 2>&1
	echo "--- sway env ---"
	for p in $(pgrep -x sway 2>/dev/null); do
		tr '\0' '\n' < /proc/$p/environ 2>/dev/null | grep -E '^(XDG_RUNTIME_DIR|WAYLAND_DISPLAY|WLR_|LIBGL|EGL_|MESA_)' | sort
	done
	echo "--- 111-sway-init (first 60 lines) ---"
	SI=$(find /usr/lib/autostart -name '111-sway-init' 2>/dev/null | head -n 1)
	if [ -n "$SI" ]; then head -n 60 "$SI"; fi
	echo "--- runtime dir ---"
	ls -la "$RUN" 2>&1
	if [ -n "$RUN" ]; then
		echo "--- swaymsg get_outputs ---"
		SWAYSOCK="$RUN/sway-ipc.0.sock" timeout 5 /usr/bin/swaymsg -t get_outputs 2>&1 | head -c 3000
		echo
	fi
} >"$CTX" 2>&1

if [ -z "$RUN" ]; then
	echo "v168-egl-fix: wayland socket not found (checked /run/0-runtime-dir and /run/*), cannot probe EGL" >/dev/kmsg
	exit 0
fi

i=0
while [ "$i" -lt 5 ]; do
	if XDG_RUNTIME_DIR="$RUN" WAYLAND_DISPLAY="$WD" /usr/sbin/v168-eglprobe >"$LOG" 2>&1; then
		break
	fi
	i=$((i + 1))
	sleep 2
done

if grep -q '^EXACT: 0$' "$LOG" && grep -q '^RELAXED [0-9]*: [1-9]' "$LOG"; then
	mkdir -p /run/systemd/system/essway.service.d
	printf '[Service]\nEnvironment=SDL_VIDEO_EGL_DRIVER=/usr/lib/libv168-eglshim.so.1\nEnvironment=SDL_VIDEODRIVER=wayland\n' \
		>/run/systemd/system/essway.service.d/v168-eglshim.conf
	systemctl daemon-reload
	echo "v168-egl-fix: no EGL config matches the exact request; EGL shim enabled for EmulationStation" >/dev/kmsg
elif grep -q '^EXACT: [1-9]' "$LOG"; then
	echo "v168-egl-fix: an EGL config matches the exact request; shim not needed" >/dev/kmsg
else
	echo "v168-egl-fix: EGL probe inconclusive, see $LOG" >/dev/kmsg
fi
exit 0
