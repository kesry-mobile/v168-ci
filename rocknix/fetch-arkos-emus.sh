#!/usr/bin/env bash
# 从 lcdyk0517/arkos4clone 拉取适配 V168（arm64 / Cortex-A53）的独立模拟器和 RetroArch 核心。
# 只挑我们实测过「64 位 aarch64 ELF 且在本机 ROCKNIX 里共享库依赖齐全、性能够用」的部分；
# 大型 3D 负载（PSP 大型 3D、PS2、GC/Wii、3DS）在这颗 4xA53 + Mali-T720 上不现实，不打包。
#
# 用法：bash rocknix/fetch-arkos-emus.sh <输出目录>
set -euo pipefail

OUT=${1:?用法: fetch-arkos-emus.sh <输出目录>}
BASE="https://raw.githubusercontent.com/lcdyk0517/arkos4clone/main"
mkdir -p "$OUT/flycast" "$OUT/drastic/config" "$OUT/drastic/system" "$OUT/cores"

CURL=(curl -fL --retry 6 --retry-delay 3 --retry-all-errors --connect-timeout 20 --speed-limit 10240 --speed-time 60 -sS)

echo "[arkos] 下载 Flycast（Dreamcast）"
"${CURL[@]}" -o "$OUT/flycast/flycast" "$BASE/rootfs/dArkOS/opt/flycastsa/flycast"

echo "[arkos] 下载 DraStic（NDS）目录文件"
DROOT="rootfs/dArkOS/opt/drastic"
for rel in drastic drastic.gptk drastic_hotkeys drastic_logo_0.raw drastic_logo_1.raw game_database.xml usrcheat.dat config/drastic.cfg system/drastic_bios_arm7.bin system/drastic_bios_arm9.bin; do
  "${CURL[@]}" -o "$OUT/drastic/$rel" "$BASE/$DROOT/$rel"
done

# 本机 /usr/lib/libretro 里原本没有的 64 位核心（PS1 NEON 优化核心、MAME 等）
CORES=(
  pcsx_rearmed_neon_libretro
  pcsx_rearmed_peops_libretro
  pcsx_rearmed_unai_libretro
  mame2003_libretro
  mame2000_libretro
  hbneo_libretro
  flycast2022_libretro
  snes9x2010_libretro
  nestopia_libretro
  fceumm_mod_libretro
  beetle-pce-fast_libretro
  beetle-pce_libretro
  beetle-supergrafx_libretro
  mednafen_wswan_libretro
  makecode_arcade_libretro
)
echo "[arkos] 下载 ${#CORES[@]} 个本机原本没有的 RetroArch 核心"
for c in "${CORES[@]}"; do
  "${CURL[@]}" -o "$OUT/cores/$c.so" "$BASE/rootfs/dArkOS/home/ark/.config/retroarch/cores/$c.so"
  # .info 有就一起拿（方便 RetroArch 菜单显示友好名字），没有也不报错
  "${CURL[@]}" -o "$OUT/cores/$c.info" "$BASE/rootfs/dArkOS/home/ark/.config/retroarch/cores/$c.info" 2>/dev/null || rm -f "$OUT/cores/$c.info"
done

# PortMaster 官方 Mono 运行库（.NET/Mono 端口需要；放进 rootfs 内置，免用户手动下载）
echo "[pm-runtime] 下载 PortMaster 官方 Mono 运行库（mono-6.12.0.122-aarch64.squashfs，约 250 MB）"
mkdir -p "$OUT/runtimes"
MONO_URL="https://github.com/PortsMaster/PortMaster-Runtime/releases/download/runtimes/mono-6.12.0.122-aarch64.squashfs"
"${CURL[@]}" -o "$OUT/runtimes/mono-6.12.0.122-aarch64.squashfs" "$MONO_URL"
"${CURL[@]}" -o "$OUT/runtimes/mono-6.12.0.122-aarch64.squashfs.md5" "$MONO_URL.md5"

# 校验所有核心二进制都是 64 位 aarch64 ELF，避免把 32 位库混进去
python3 - "$OUT" <<'PY'
import glob, os, sys
out = sys.argv[1]
bins = [os.path.join(out, "flycast/flycast"), os.path.join(out, "drastic/drastic")] + sorted(glob.glob(os.path.join(out, "cores/*.so")))
for b in bins:
    h = open(b, "rb").read(20)
    assert h[:4] == b"\x7fELF" and h[4] == 2 and h[18] | (h[19] << 8) == 183, "不是 64 位 aarch64 ELF: %s" % b
print("[arkos] 已核对 %d 个二进制均为 64 位 aarch64 ELF" % len(bins))
# 核对 Mono squashfs 的 md5 和 squashfs 魔数
import hashlib
mroot = os.path.join(out, "runtimes", "mono-6.12.0.122-aarch64.squashfs")
mh = hashlib.md5()
with open(mroot, "rb") as fh:
    while True:
        chunk = fh.read(4 * 1024 * 1024)
        if not chunk:
            break
        mh.update(chunk)
expected = open(mroot + ".md5").read().split()[0].strip().lower()
assert mh.hexdigest() == expected, "Mono 运行库 MD5 不符: %s != %s" % (mh.hexdigest(), expected)
assert open(mroot, "rb").read(4) == b"hsqs", "Mono 运行库不是 squashfs"
print("[pm-runtime] Mono 运行库 MD5 与 squashfs 魔数校验通过")
PY

du -sh "$OUT"
