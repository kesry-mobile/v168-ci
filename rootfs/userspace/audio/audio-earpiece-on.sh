#!/bin/sh
# V168 (MT6735 + MT6328): 听筒 (earpiece) 出声 —— 真机验收通过的可复现配方
#
# 通路:  DL1(DRAM 里的正弦) -> AFE 连接 I05->O03 / I06->O04
#        -> ADDA / DL_SRC2 -> MTKAIF (GPIO143 AUD_CLK_MOSI / 144 AUD_DAT_MISO / 145 AUD_DAT_MOSI)
#        -> PMIC MT6328 AFE -> DAC -> "voice" 驱动 -> 听筒
#
# 前置: 内核模块 v168_audio_probe 已 insmod (控制口 /sys/devices/platform/audio-probe/run)
# 依赖:  /sys/kernel/debug/regmap/10001000.pwrap/registers 可读 (PMIC 回读)
#
# 来源: 厂商 BSP mt_soc_audio_v3/ 逐字序列
#   mt_soc_codec_63xx.c:1331-1362  TurnOnDacPower()      (PMIC 数字侧)
#   mt_soc_codec_63xx.c:1622-1675  Voice_Amp_Change(true) (PMIC 模拟侧, 听筒)
#   mt_soc_pcm_dl1.c:434-437       SetConnection(I05,O03)/(I06,O04)
#   mt_soc_pcm_dl1.c (DENALI 块)   AFE_PMIC_NEWIF_CFG0 / DL_SRC2_CON0 的 48k 写法
# 每个改动都带 PORT 注释, 便于回溯。

RUN=/sys/devices/platform/audio-probe/run
RR=/sys/kernel/debug/regmap/10001000.pwrap/registers

rd()  { awk -v a="$1" "\$1==a\":\" {print \$2; exit}" $RR; }
p()   { printf "preg %s %x\n" "$1" "$2" > $RUN; }                 # 无掩码写
rmw() { c=$((0x$(rd "$1"))); n=$(( (c & ~$2) | ($3 & $2) )); printf "preg %s %x\n" "$1" "$n" > $RUN; }

# ---------------- SoC (AFE) 侧 ----------------
echo up > $RUN;   sleep 1        # 时钟/门控 + MTKAIF 引脚 mode1
echo dl1 > $RUN;  sleep 1        # DRAM 正弦缓冲 + DL1 内存接口开启
echo socdl > $RUN; sleep 1       # AFE_ADDA_DL_SRC2_CON0/CON1 + UL_DL_CON0
echo "aregw 24 200000" > $RUN    # PORT AFE_CONN1 bit21 = I05->O03 (DL1 L -> PMIC DAC)
echo "aregw 28 40" > $RUN        # PORT AFE_CONN2 bit6  = I06->O04 (DL1 R -> PMIC DAC)
echo "aregw 14 aaa" > $RUN       # PORT AFE_DAC_CON1: MEM_DL1/DL2/I2S 速率 = 索引 10 (48k)

# ---------------- PMIC 数字侧 (TurnOnDacPower) ----------------
rmw 028a 0x1 0x1                 # TOP_CLKSQ bit0 = CLKSQ 26MHz 使能
p 028c 0x1                       # TOP_CLKSQ_SET: 打开 26MHz 源
p 0240 0x7000                    # TOP_CKPDN_CON0_CLR: AUDNCP 引擎 + AUD 26M
sleep 0.35
rmw 0cec 0x2 0x0                 # AUDDEC_ANA_CON8: clear bit1 -> Enable AUDGLB
p 2014 0x003a                    # AFE_AUDIO_TOP_CON0: 上电 (DL 不复位)
p 2020 0x0006                    # AFUNC_AUD_CON2: sdm audio fifo clk on
p 201c 0xc3a1                    # AFUNC_AUD_CON0: scrambler clk on
p 2020 0x0003                    # AFUNC_AUD_CON2: sdm power on
p 2020 0x000b                    # AFUNC_AUD_CON2: sdm fifo enable
p 2008 0x001e                    # AFE_DL_SDM_CON1: 衰减增益
p 2000 0x0001                    # AFE_UL_DL_CON0: [0] afe enable
p 2038 0x8330                    # AFE_PMIC_NEWIF_CFG0 = (freq8<<12)|0x330  <- 48k 索引 8
p 2002 0x8300                    # AFE_DL_SRC2_CON0_H  = (freq8<<12)|0x300
p 2004 0x0001                    # AFE_DL_SRC2_CON0_L: turn on dl
p 2012 0x0000                    # PMIC_AFE_TOP_CON0: DL 走正常通路(不是内部 sine table)
p 2040 0x0008                    # AFE_SGEN_CFG0: 保持安卓实测的空闲值
p 2042 0x0101                    # AFE_SGEN_CFG1

# ---------------- PMIC 模拟侧 (Voice_Amp_Change(true)) ----------------
p 0d06 0x0001                    # AUDNCP_CLKDIV_CON1: DA_600K_NCP_VA18
p 0d08 0x002b                    # AUDNCP_CLKDIV_CON2: NCP clk 604kHz
p 0d04 0x0001                    # AUDNCP_CLKDIV_CON0: toggle RG_DIVCKS_CHG
p 0d0c 0x0000                    # AUDNCP_CLKDIV_CON4
p 0d0a 0x0000                    # AUDNCP_CLKDIV_CON3: enable NCP
rmw 0ce8 0xfeeb 0x0a40           # AUDDEC_ANA_CON6: enable HC LDO 1.5V
rmw 0ce8 0xfeeb 0x2ac0           # AUDDEC_ANA_CON6: enable LC LDO 1.5V
rmw 0cea 0x8000 0x8000           # AUDDEC_ANA_CON7: enable NV regulator (-1.5V)
p 0800 0x0000                    # ZCD_CON0: disable AUD_ZCD
p 0cdc 0xe080                    # AUDDEC_ANA_CON0
rmw 0ce8 0xfeeb 0x2ac0           # AUDDEC_ANA_CON6: IBIST
p 0ce4 0x0400                    # AUDDEC_ANA_CON4: enable HS(voice) drivers bias
p 0ce6 0x5490                    # AUDDEC_ANA_CON5: ibias 优化
sleep 0.1
p 0806 0x001f                    # ZCD_CON3: voice gain 最低 (-40dB) 先静音
p 0cde 0x1000                    # AUDDEC_ANA_CON1: voice De_OSC + STBENH
rmw 0ce8 0xfeeb 0x2ac2           # AUDDEC_ANA_CON6: enable AUD_CLK
p 0cdc 0xe089                    # AUDDEC_ANA_CON0: enable Audio DAC
p 0cdc 0xe109                    # AUDDEC_ANA_CON0: switch HS MUX to audio DAC
p 0cdc 0xe119                    # AUDDEC_ANA_CON0: <<< enable voice driver (出声点)
sleep 0.1
p 0806 0x000c                    # ZCD_CON3: voice gain index12 = -4dB（厂商表: 0=+8dB, 8=0dB, 18=-10dB；默认取小，别吵人）

echo "earpiece on (tone if DL1 sine is running)"
