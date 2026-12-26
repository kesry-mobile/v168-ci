#!/bin/sh
# 开机后把声卡的扬声器通路和默认音量设好（音量保持温和，不设太大）。
# 只调 wpctl 和 amixer，不调用 systemctl。
export XDG_RUNTIME_DIR=/var/run/0-runtime-dir

# 确认扬声器（I2S3 外放功放通路）开关打开
for n in "I2S3_CH1 DL1_CH1" "I2S3_CH2 DL1_CH2"; do
	amixer -c 0 cset "name=$n" 1 >/dev/null 2>&1 || true
done

i=0
while [ "$i" -lt 20 ]; do
	OUT=$(wpctl status 2>/dev/null)
	if printf '%s\n' "$OUT" | grep -q 'Built-in Audio'; then
		wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.30 2>/dev/null || true
		echo "v168-audio: default sink volume set to 0.30" >/dev/kmsg
		exit 0
	fi
	i=$((i + 1))
	sleep 1
done
echo "v168-audio: Built-in Audio sink not found after 20s" >/dev/kmsg
exit 0
