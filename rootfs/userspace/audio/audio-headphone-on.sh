#!/bin/sh
# V168 (MT6735 + MT6328): 耳机 (headphone) 出声 —— 真机验收通过
#
# 与 audio-earpiece-on.sh 共用同一条数字通路
# (DL1 -> AFE 连接 I05->O03/I06->O04 -> ADDA/DL_SRC2 -> MTKAIF -> PMIC DAC)，
# 只把 PMIC 模拟侧从 "voice"(听筒) 换成 "HPR/HPL"(耳机)。
#
# 来源: 厂商 mt_soc_codec_63xx.c:1448-1531  Audio_Amp_Change(LEFT1, true)  逐字
#       HeadsetVoloumeSet() 63xx.c:1418-1446 -> 末态 ZCD_CON2 = 0x0408
#       数字侧同 audio-earpiece-on.sh (TurnOnDacPower)
# 注意: 听筒与耳机共用 PMIC DAC，AUDDEC_ANA_CON0 的末态互斥
#       (听筒 0xE119 / 耳机 0xF46F)，同一次只能开一个。

RUN=/sys/devices/platform/audio-probe/run
RR=/sys/kernel/debug/regmap/10001000.pwrap/registers
rd()  { awk -v a="$1" "\$1==a\":\" {print \$2; exit}" $RR; }
p()   { printf "preg %s %x\n" "$1" "$2" > $RUN; }
rmw() { c=$((0x$(rd "$1"))); n=$(( (c & ~$2) | ($3 & $2) )); printf "preg %s %x\n" "$1" "$n" > $RUN; }

# ---------------- SoC (AFE) 侧 (与听筒相同) ----------------
echo up > $RUN;    sleep 1
echo dl1 > $RUN;   sleep 1
echo socdl > $RUN; sleep 1
echo "aregw 24 200000" > $RUN     # PORT AFE_CONN1 bit21 = I05->O03
echo "aregw 28 40" > $RUN         # PORT AFE_CONN2 bit6  = I06->O04
echo "aregw 14 aaa" > $RUN        # PORT 48k

# ---------------- PMIC 数字侧 (TurnOnDacPower) ----------------
rmw 028a 0x1 0x1; p 028c 0x1; p 0240 0x7000; sleep 0.35
rmw 0cec 0x2 0x0
p 2014 0x003a; p 2020 0x6; p 201c 0xc3a1; p 2020 0x3; p 2020 0xb
p 2008 0x1e; p 2000 0x1
p 2038 0x8330; p 2002 0x8300; p 2004 0x1; p 2012 0x0
p 2040 0x8; p 2042 0x101

# ---------------- PMIC 模拟侧: 耳机 HPR/HPL ----------------
p 0d06 0x0001                    # AUDNCP_CLKDIV_CON1
p 0d08 0x002b                    # AUDNCP_CLKDIV_CON2
p 0d04 0x0001                    # AUDNCP_CLKDIV_CON0
p 0d0c 0x0000                    # AUDNCP_CLKDIV_CON4
p 0d0a 0x0000                    # AUDNCP_CLKDIV_CON3
rmw 0ce8 0xfeeb 0x0a41           # AUDDEC_ANA_CON6: HC LDO + VA33REFGEN
rmw 0ce8 0xfeeb 0x2ac1           # AUDDEC_ANA_CON6: LC LDO
rmw 0cea 0x8000 0x8000           # AUDDEC_ANA_CON7: NV regulator
p 0800 0x0000                    # ZCD_CON0
p 0cdc 0xe080                    # AUDDEC_ANA_CON0
rmw 0ce8 0xfeeb 0x2ac0           # IBIST
p 0ce4 0x0700                    # AUDDEC_ANA_CON4: enable HP & HS bias
p 0ce6 0x5490                    # AUDDEC_ANA_CON5
sleep 0.1
p 0804 0x0f9f                    # ZCD_CON2: HPR/HPL gain min (-40dB)
p 0806 0x001f                    # ZCD_CON3: voice gain min
p 0cde 0x0480                    # AUDDEC_ANA_CON1: HP De_OSC + STBENH
p 0cde 0x1480                    # voice De_OSC + STBENH
p 0cdc 0xe090                    # enable voice driver
p 0cde 0x14a0                    # enable pre-charge buffer
sleep 0.1
rmw 0ce8 0xfeeb 0x2ac2           # enable AUD_CLK
p 0cdc 0xe09f                    # enable Audio DAC
p 0804 0x070e                    # HPR/HPL gain index14 = -6dB（厂商表: 0=+8dB, 8=0dB, 18=-10dB；默认取小，别吵人）
p 2032 0xf000; p 2034 0xf000; p 2036 0x0001   # AFE_DL_DC_COMP_CFG0/1/2
p 2032 0x7f00; p 2034 0x7f00; p 2036 0x0001
sleep 0.15
p 0cdc 0xf49f                    # switch HP MUX to audio DAC
p 0cdc 0xf4ff                    # <<< enable HPR/HPL (出声点)
sleep 0.1
p 0cde 0x1480
p 0cde 0x0480                    # disable pre-charge buffer
p 0cdc 0xf46f                    # disable voice buffer & open HS input MUX
p 0ce4 0x0300                    # disable HS drivers bias
p 0804 0x0408                    # HeadsetVoloumeSet -> HPR/HPL 增益 (索引 8)

echo "headphone on"
