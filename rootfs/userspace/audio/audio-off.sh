#!/bin/sh
# V168 (MT6735 + MT6328): 干净关闭音频（听筒/耳机）；对应厂商的 OFF 序列
#
# 来源:
#   Audio_Amp_Change(false)  mt_soc_codec_63xx.c:1534-1557
#   TurnOffDacPower()        mt_soc_codec_63xx.c:1364-1384
# 顺序: 先关模拟输出(HPR/HPL 或 voice) -> 再关 DAC/数字 -> 最后关时钟
# 用法: sh audio-off.sh

RUN=/sys/devices/platform/audio-probe/run
RR=/sys/kernel/debug/regmap/10001000.pwrap/registers
rd()  { awk -v a="$1" "\$1==a\":\" {print \$2; exit}" $RR; }
p()   { printf "preg %s %x\n" "$1" "$2" > $RUN; }
rmw() { c=$((0x$(rd "$1"))); n=$(( (c & ~$2) | ($3 & $2) )); printf "preg %s %x\n" "$1" "$n" > $RUN; }

# ---- 1) 模拟输出关断 (Audio_Amp_Change(false)) ----
rmw 0804 0x0f80 0x0f80        # ZCD_CON2: HPR gain -> 最低
rmw 0804 0x001f 0x001f        # ZCD_CON2: HPL gain -> 最低
rmw 0806 0x001f 0x001f        # ZCD_CON3: voice gain -> 最低
p 0cdc 0xf40f                 # AUDDEC_ANA_CON0: Disable HPR/HPL
p 0cdc 0x0000                 # AUDDEC_ANA_CON0: Disable Audio DAC
p 0ce4 0x0000                 # AUDDEC_ANA_CON4: disable drivers bias
rmw 0ce8 0xfeeb 0x2ac0        # AUDDEC_ANA_CON6: disable AUD_CLK
rmw 0cea 0x8000 0x0000        # AUDDEC_ANA_CON7: NV regulator off
rmw 0ce8 0xfeeb 0x0001        # AUDDEC_ANA_CON6: disable cap-less LDOs

# ---- 2) 数字侧关断 (TurnOffDacPower) ----
p 2004 0x0000                 # AFE_DL_SRC2_CON0_L: turn off dl
p 2000 0x0000                 # AFE_UL_DL_CON0: turn off afe
sleep 0.3
rmw 2014 0x0040 0x0040        # AFE_AUDIO_TOP_CON0: down-link power down
p 0d04 0x0000                 # AUDNCP_CLKDIV_CON0
p 0d06 0x0000                 # AUDNCP_CLKDIV_CON1: DA_600K_NCP_VA18 off
p 0d0a 0x0001                 # AUDNCP_CLKDIV_CON3: Disable NCP
rmw 0cec 0x0002 0x0002        # AUDDEC_ANA_CON8: NvregEnable(false)
p 028e 0x0001                 # TOP_CLKSQ_CLR
rmw 028a 0x0001 0x0000        # TOP_CLKSQ: CLKSQ off
p 023e 0x7000                 # TOP_CKPDN_CON0_SET: audio 26M/AUDNCP 关

# ---- 3) 模拟输出末态 (voice 也关) ----
p 0cdc 0xe100
p 0cdc 0xe000
p 0cdc 0x0000

# ---- 4) SoC 侧停止 ----
echo i2sstop > $RUN
echo dl1stop > $RUN
echo down    > $RUN

sleep 0.5
echo "audio off:  ANA_CON0=$(rd 0cdc) ANA_CON6=$(rd 0ce8) ANA_CON7=$(rd 0cea)  DL_SRC2_L=$(rd 2004) UL_DL=$(rd 2000) TOP_CON0=$(rd 2014) CLKSQ=$(rd 028a) CKPDN0=$(rd 023c)"

# ---- 4) TFA9890 功放(扬声器): PWDN=1 + 探针 down ----
# 来源: 主线 tfa989x 停止路径；实测 STATUS 回到 0x025D 即静音
# 注意: 本板 I2C 总线号是动态的，实测 TFA9890 在 /dev/i2c-1 (11009000.i2c)
i2cset -y 1 0x34 0x09 0x82 0x65 i 2>/dev/null
[ -e $RUN ] && echo down > $RUN
