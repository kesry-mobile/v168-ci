#!/bin/sh
# V168 扬声器出声 —— 已在真机验收通过（用户确认"持续音调/嗡嗡声"）
#
# 扬声器 = NXP TFA9890 智能功放 (I2C 0x34)，由 SoC AFE 的 I2S 输出喂数据。
#
# ★★ 根因（此前 R38/R39 全部尝试失败的原因）★★
#   topckgen 的 AUDDIV_0 (0x120) 一直停在*空闲态*值 0x33000fbf，
#   也就是 SoC I2S 分频器没有按播放速率编程 —— I2S 没有可用时钟。
#   安卓播放态真值 = 0x330005b4。改成它以后：
#       0x025D (功放启动前空闲) -> 0xC25D (AREFs/AMPS 就绪)
#       -> 写主线 bypass 配置 -> 0xD0DD (SWS=1 功率级开关 = 出声)
#   判据（NXP STATUS 位）：SWS(bit12)=1 表示真的在推喇叭；
#   CLIPS(bit7)=1 表示削顶（所以偏响/失真）；AREFs(15)/AMPS(14)/CLKS(6) 应=1。
#
# ★ 采样率必须"三处一致 = 44.1 kHz"：
#     topckgen AUDDIV_0        0x330005b4
#     AFE_DAC_CON1 bits[11:8]  9   (MTK 枚举 44K=9，48K=10；注意 8 是 32K)
#     AFE_I2S_CON1/3  bits[11:8]=9  -> 0x190b（= 安卓播放态真值）
#     TFA9890 I2SREG           0x701B（TFA 自己的表：44100=7；CHSA=0 取 I2S 左声道）
#   之前写成 0x180b(=32k) / I2SREG=0x801B(48k) 都与此不符。
#
# 用法： sh audio-speaker-on.sh          # 出声
#        sh audio-off.sh                 # 关（含功放 PWDN）
set -e
R=/sys/devices/platform/audio-probe/run
[ -e "$R" ] || insmod /lib/modules/$(uname -r)/v168-audio-probe.ko
B="-y 1 0x34"

echo down > $R; sleep 1
echo up   > $R; sleep 1
# 测试音幅度：默认只 5%（模块默认也是 5%）。要更轻就 echo "vol 1" > $R
echo "vol 5" > $R

# --- 关键：把 SoC I2S 分频器设成安卓播放态值 ---
echo "treg 120 330005b4" > $R; sleep 0.3

# --- AFE 按安卓播放态逐位对齐（44.1k）---
for p in "0x0 0x09044240" "0x10 0x18000003" "0x14 0x00000999" \
         "0x20 0x00400020" "0x24 0x00200000" "0x28 0x00000040" \
         "0x34 0x0000190b" "0x38 0x08000000" "0x4c 0x0000190b" \
         "0x6c 0x0019e01b" "0xcc 0x003f0000" "0x3d8 0x000503ff" \
         "0x108 0x73001803" "0x124 0x00000001" "0x3a0 0x00000091"; do
	set -- $p; echo "aregw $1 $2" > $R; sleep 0.08
done

# --- I2S 引脚：78/79/80 + GPIO9(MCK)，安卓自己用的就是这一组(mode 3) ---
echo i2smux 1 > $R; sleep 0.4
echo dl1     > $R; sleep 0.5        # DL1 DMA 正弦（750 Hz @48k，44.1k 下约 689 Hz）

# --- TFA9890 第一步：先放 PWDN，等 DSP 管理器把功放使能（AMPS/AREFs 起来）---
# ★ 顺序很关键（实测）：若直接从 PWDN=1 跳去写 bypass 的 SYS_CTRL(0x0008)，
#   功放只停在 0x825D（AREFs=1 但 AMPS=0 / SWS=0）=> 不出声。
#   必须先让它到 0xC25D（AMPS=1，DSP 使能），再切 bypass，才能到 0xD0DD（出声）。
i2cset $B 0x09 0x82 0x65 i; sleep 0.2        # 确保处于 PWDN
i2cset $B 0x09 0x82 0x64 i                   # 释放 PWDN（保留 DSP 模式位）
for _i in 1 2 3 4 5 6 7 8 9 10; do
	r=$(i2cget $B 0x00 w)                # i2cget w 读回是字节交换的
	h=${r#0x}; l=${h#??}; h=${h%??}
	[ $((0x$l$h & 0x4000)) -ne 0 ] && break   # AMPS(bit14) 已置位
	sleep 0.2
done
echo "  after PWDN release: $(i2cget $B 0x00 w)  (期望 0xC25D 方向，AMPS=1)"

# --- TFA9890 第二步：切到主线 tfa989x_dsp_bypass 路线（不需要厂商 DSP container）---
i2cset $B 0x40 0x5a 0x6b i; sleep 0.05   # HIDE_UNHIDE_KEY 解锁
i2cset $B 0x59 0x00 0x03 i; sleep 0.05   # PLL 补丁
i2cset $B 0x40 0x00 0x00 i; sleep 0.05   # 上锁
i2cset $B 0x47 0x7b 0xe1 i; sleep 0.05   # CURRENTSENSE2
i2cset $B 0x04 0x70 0x1b i; sleep 0.05   # I2SREG: 44.1k + CHSA=0（bypass 取 I2S）
i2cset $B 0x0a 0x06 0xc3 i; sleep 0.05   # I2S_SEL: 8Ω
i2cset $B 0x09 0x00 0x08 i; sleep 0.05   # SYS_CTRL: AMPE=1，清 DCA/CFE/AMPC，清 PWDN

sleep 0.5
echo -n "TFA9890 STATUS (bit12 SWS=1 才是真在推喇叭): "
i2cget $B 0x00 w
