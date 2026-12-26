#!/bin/sh
# 开机把声卡切到已验证可用的 pro-audio（直通 ALSA hw:0,0）输出、开启 I2S3 扬声器通路并设温和音量。
# 只调 wpctl 和 amixer，不调用 systemctl；音频硬件不依赖 UCM，稳定出扬声器声音。
export XDG_RUNTIME_DIR=/var/run/0-runtime-dir

i=0
while [ "$i" -lt 30 ]; do
	DEV=$(wpctl status 2>/dev/null | grep "Built-in Audio" | grep "alsa" | grep -o "[0-9][0-9]*" | head -1)
	if [ -n "$DEV" ]; then
		wpctl set-profile "$DEV" 1 >/dev/null 2>&1 || true
		sleep 1
		SINK=$(wpctl status 2>/dev/null | grep "Built-in Audio Pro" | grep -o "[0-9][0-9]*" | head -1)
		for n in "I2S3_CH1 DL1_CH1" "I2S3_CH2 DL1_CH2"; do
			amixer -c 0 cset name="$n" 1 >/dev/null 2>&1 || true
		done
		if [ -n "$SINK" ]; then
			wpctl set-default "$SINK" >/dev/null 2>&1 || true
			wpctl set-volume "$SINK" 0.35 >/dev/null 2>&1 || true
			echo "v168-audio: pro-audio sink=$SINK volume=0.35 I2S3 on" >/dev/kmsg
			exit 0
		fi
	fi
	i=$((i + 1))
	sleep 2
done
echo "v168-audio: Built-in Audio Pro sink not found in time" >/dev/kmsg
exit 0
