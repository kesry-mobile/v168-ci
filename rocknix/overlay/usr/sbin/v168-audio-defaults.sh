#!/bin/sh
# 默认使用原生 PipeWire 自定义节点 v168_speaker（16 位 S16_LE 输出到 hw:0,0），开启 I2S3 扬声器混音通路。
# 不调用 systemctl；只用 wpctl / amixer 并带超时循环。
export XDG_RUNTIME_DIR=/var/run/0-runtime-dir

i=0
while [ "$i" -lt 30 ]; do
	for n in "I2S3_CH1 DL1_CH1" "I2S3_CH2 DL1_CH2"; do
		amixer -c 0 cset name="$n" 1 >/dev/null 2>&1 || true
	done
	SID=$(wpctl status 2>/dev/null | grep "V168 Speaker 16bit" | grep -o "[0-9][0-9]*" | head -1)
	if [ -n "$SID" ]; then
		wpctl set-default "$SID" >/dev/null 2>&1 || true
		wpctl set-volume "$SID" 0.30 >/dev/null 2>&1 || true
		echo "v168-audio: default sink v168_speaker id=$SID volume=0.30" >/dev/kmsg
		exit 0
	fi
	i=$((i + 1))
	sleep 2
done
echo "v168-audio: v168_speaker sink not found in time" >/dev/kmsg
exit 0
