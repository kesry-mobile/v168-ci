#!/bin/sh
# V168：EmulationStation 向 EGL 要的图形配置在这台机器上找不到（Couldn't find matching EGL config），
# 而 sway 用同一个 GPU（panfrost）是正常的。这里等 sway 起来后用 v168-eglprobe 查清楚是哪一项要求不满足；
# 如果只是某几项要求的问题（原条件找不到、放宽后能找到），就让 EmulationStation 通过垫片库
# /usr/lib/libv168-eglshim.so.1 加载 EGL —— 它在原条件找不到配置时会自动放宽这几项。图形仍然由 GPU 画。
LOG=/run/v168-eglprobe.txt

RUN=
i=0
while [ "$i" -lt 30 ]; do
	for d in /run/user/0 /run/user/1000; do
		if [ -S "$d/wayland-1" ]; then
			RUN=$d
			break 2
		fi
	done
	i=$((i + 1))
	sleep 1
done
if [ -z "$RUN" ]; then
	echo "v168-egl-fix: sway socket not found, cannot probe EGL" >/dev/kmsg
	exit 0
fi

i=0
while [ "$i" -lt 5 ]; do
	if XDG_RUNTIME_DIR="$RUN" WAYLAND_DISPLAY=wayland-1 /usr/sbin/v168-eglprobe >"$LOG" 2>&1; then
		break
	fi
	i=$((i + 1))
	sleep 2
done

if grep -q '^EXACT: 0$' "$LOG" && grep -q '^RELAXED [0-9]*: [1-9]' "$LOG"; then
	mkdir -p /run/systemd/system/essway.service.d
	printf '[Service]\nEnvironment=SDL_VIDEO_EGL_DRIVER=/usr/lib/libv168-eglshim.so.1\n' \
		>/run/systemd/system/essway.service.d/v168-eglshim.conf
	systemctl daemon-reload
	echo "v168-egl-fix: no EGL config matches the exact request; EGL shim enabled for EmulationStation" >/dev/kmsg
elif grep -q '^EXACT: [1-9]' "$LOG"; then
	echo "v168-egl-fix: an EGL config matches the exact request; shim not needed" >/dev/kmsg
else
	echo "v168-egl-fix: EGL probe inconclusive, see $LOG" >/dev/kmsg
fi
exit 0
