#!/usr/bin/env bash
# V168 的 ROCKNIX rootfs：官方 ROCKNIX 发布包的 SYSTEM（用户态）+ V168 内核的模块 / 固件 / 设备配置，
# 装进一个 ext4 镜像（刷到 linux 分区），同时抽出官方 KERNEL 里内嵌的 initramfs（boot.img 的 ramdisk 段用）。
#
# 为什么这样做：ROCKNIX 自己的构建系统（LibreELEC 那一套）要从工具链开始编几千个包，一次好几个小时，
# 还要给上游加一个 V168 设备。官方 H700 镜像和本机是同一档 CPU（4xA53），用户态原样可用；设备相关的部分
# 只有内核、模块、固件和几份配置，所以只换这些。
#
# linux 分区上的布局（ext4，卷标 rocknix；initramfs 按 boot=FOLDER=LABEL=rocknix disk=FOLDER=LABEL=rocknix 找）：
#   /rocknix_flash/SYSTEM      用户态 squashfs（zstd），只读，挂成根
#   /rocknix_flash/KERNEL      V168 内核 Image（留档，真正引导用的是 boot 分区里的 boot.img）
#   /rocknix_storage/          ROCKNIX 的 /storage：roms / bios / 存档 / 设置都在这里
#
# 需要：tar python3 squashfs-tools(zstd) e2fsprogs device-tree-compiler sudo；只在 CI 里跑（项目规定不在本地构建）。
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
CI_ROOT=$(cd "${SCRIPT_DIR}/.." && pwd)

TAR_FILE=""
MODULES_DIR=""
WMTCTL=""
FIRMWARE_DIR=""
OVERLAY_DIR="${SCRIPT_DIR}/overlay"
STUBS_DIR="${SCRIPT_DIR}/stubs"
DTB=""
KERNEL_IMAGE=""
THEMES_SRC=""      # fetch-themes.sh 的输出目录；不给就不装社区主题
DEFAULT_THEME="New-Switch2"     # 默认主题：New Switch 2（配合 V168 定制 ES 的原生 Switch 首页与方形封面网格列表）
OVERLAY_TARBALL=""  # libretro/common-overlays 的源码包（取触摸手柄覆盖层用）；不给就不装
OVERLAY_COMMIT=ea3f2bf187ae814fdd90431cf796dfe1438cf98c   # 与 ROCKNIX 的 retroarch-overlays 包同一个提交
OVERLAY_SHA256=4025f26129d3278aa650acffab6a7823c79299d0de0dd9e2599440fb47e649dd
OUT=""
WORK=""
LEVEL=19
PART_LABEL=rocknix

usage() {
  cat <<EOF
用法：$0 --tar <ROCKNIX-*.tar> --modules <lib/modules 目录> --wmtctl <wmtctl> --firmware <WMT 固件目录> \\
         --dtb <v168.dtb> [--kernel-image <Image>] --out <输出目录>
       [--overlay DIR] [--stubs DIR] [--work DIR] [--level N]

  --tar           官方 ROCKNIX 发布包（.tar，里面有 target/KERNEL、target/SYSTEM）
  --modules       内核 job 的 modules_install 结果（lib/modules/<内核版本>/…）
  --wmtctl        wmtctl（Go 静态二进制，arm64）
  --firmware      WMT 固件目录（artifacts/wmt/firmware，含 WMT_SOC.cfg）
  --dtb           V168 的 dtb：读 model 来核对设备 quirk 目录名
  --kernel-image  V168 的 Image，留档到 rocknix_flash/KERNEL
  --themes        fetch-themes.sh 解好的社区主题目录（每个主题一个子目录），装进 /usr/share/themes
  --overlay-tarball  libretro/common-overlays 源码包（archive/<提交>.tar.gz），装触摸手柄覆盖层
  --out           输出目录：initramfs.cpio.gz、SYSTEM、v168-rocknix-rootfs.simg、rocknix-rootfs-info.txt
  --level         squashfs 的 zstd 压缩级别（默认 19，与 ROCKNIX 自己的镜像一致）
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --tar) TAR_FILE=$2; shift 2 ;;
    --modules) MODULES_DIR=$2; shift 2 ;;
    --wmtctl) WMTCTL=$2; shift 2 ;;
    --firmware) FIRMWARE_DIR=$2; shift 2 ;;
    --overlay) OVERLAY_DIR=$2; shift 2 ;;
    --stubs) STUBS_DIR=$2; shift 2 ;;
    --dtb) DTB=$2; shift 2 ;;
    --kernel-image) KERNEL_IMAGE=$2; shift 2 ;;
    --themes) THEMES_SRC=$2; shift 2 ;;
    --overlay-tarball) OVERLAY_TARBALL=$2; shift 2 ;;
    --out) OUT=$2; shift 2 ;;
    --work) WORK=$2; shift 2 ;;
    --level) LEVEL=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数：$1" >&2; usage >&2; exit 1 ;;
  esac
done

[ -n "$TAR_FILE" ] && [ -n "$MODULES_DIR" ] && [ -n "$WMTCTL" ] && [ -n "$FIRMWARE_DIR" ] && [ -n "$DTB" ] && [ -n "$OUT" ] \
  || { echo "缺少必填参数（--tar --modules --wmtctl --firmware --dtb --out）" >&2; usage >&2; exit 1; }
[ -f "$TAR_FILE" ] || { echo "找不到 ROCKNIX 发布包：$TAR_FILE" >&2; exit 1; }
[ -d "$MODULES_DIR" ] || { echo "找不到模块目录：$MODULES_DIR" >&2; exit 1; }
[ -f "$WMTCTL" ] || { echo "找不到 wmtctl：$WMTCTL" >&2; exit 1; }
[ -f "$FIRMWARE_DIR/WMT_SOC.cfg" ] || { echo "WMT 固件目录里没有 WMT_SOC.cfg：$FIRMWARE_DIR" >&2; exit 1; }
[ -f "$DTB" ] || { echo "找不到 dtb：$DTB" >&2; exit 1; }
for tool in tar python3 unsquashfs mksquashfs mkfs.ext4 e2fsck debugfs fdtget; do
  command -v "$tool" >/dev/null 2>&1 || { echo "CI 缺工具：$tool" >&2; exit 1; }
done

SUDO="sudo"
[ "$(id -u)" = 0 ] && SUDO=""
OUT=$(mkdir -p "$OUT" && cd "$OUT" && pwd)
mkdir -p "${WORK:-/var/tmp}"
WORK=$(mktemp -d "${WORK:-/var/tmp}/v168-rocknix.XXXXXX")
cleanup() {
  # 解出来的文件属于 root，普通用户删不掉
  $SUDO rm -rf "$WORK"
}
trap cleanup EXIT

log() { echo "[rocknix] $*"; }
die() { echo "[rocknix] 错误：$*" >&2; exit 1; }
check() { # check <描述> <命令...>：失败就退出
  local desc=$1; shift
  if "$@"; then echo "  OK   $desc"; else echo "  FAIL $desc" >&2; exit 1; fi
}

# ---------------------------------------------------------------- 1. 官方包：KERNEL / SYSTEM
log "解包 $(basename "$TAR_FILE")"
mkdir -p "$WORK/pkg"
tar xf "$TAR_FILE" -C "$WORK/pkg" --wildcards '*/target/KERNEL' '*/target/SYSTEM' '*/RELEASE'
RKERNEL=$(ls "$WORK"/pkg/*/target/KERNEL)
RSYSTEM=$(ls "$WORK"/pkg/*/target/SYSTEM)
RRELEASE=$(head -1 "$WORK"/pkg/*/RELEASE)
log "ROCKNIX 版本：$RRELEASE"

# ---------------------------------------------------------------- 2. initramfs（内嵌在官方 KERNEL 里）
python3 "${SCRIPT_DIR}/extract_initramfs.py" "$RKERNEL" "$OUT/initramfs.cpio.gz" | tail -2
# 官方原样留一份备查。正常镜像用的这份由 patch-initramfs.py 改过：init 每做完一步和每次 mount 都往 /dev/kmsg 打一行
# 「v168-initramfs: …」（卡在 initramfs 里时屏幕最后一行就是卡住的位置）；跳过换控制台字体和清屏画图标两步
# （第一次实机启动时屏幕就是在这附近变黑的）。不再在 initramfs 里建 USB 串口 gadget（USB 改由内核
# usb-conn-gpio + v168-usb-mode.service 做 OTG 角色管理）。
cp "$OUT/initramfs.cpio.gz" "$OUT/initramfs-official.cpio.gz"
python3 "${SCRIPT_DIR}/patch-initramfs.py" "$OUT/initramfs-official.cpio.gz" "$OUT/initramfs.cpio.gz" "$MODULES_DIR"

# ---------------------------------------------------------------- 3. SYSTEM → 目录
log "unsquashfs（以 root 身份，保留文件属主）"
$SUDO unsquashfs -no-xattrs -no-progress -d "$WORK/system" "$RSYSTEM" >/dev/null
SYS="$WORK/system"

# ---------------------------------------------------------------- 4. 内核模块
# ROCKNIX 运行时把 usr/lib/kernel-overlays/base/lib/modules/<内核版本> 软链到 /run/kernel-overlays/modules，
# 再由 /usr/lib/modules 指过去；initramfs 还会检查这个 <内核版本> 目录存不存在。
OVERLAY_BASE="$SYS/usr/lib/kernel-overlays/base"
KVER=$(ls "$MODULES_DIR" | head -1)
[ -n "$KVER" ] && [ -d "$MODULES_DIR/$KVER" ] || die "模块目录里没有 <kver>/：$MODULES_DIR"
[ -f "$MODULES_DIR/$KVER/modules.dep" ] || die "模块目录不完整（没有 modules.dep）：$MODULES_DIR/$KVER"
if find "$MODULES_DIR/$KVER" -name '*.ko.*' | grep -q .; then
  die "模块是压缩的（.ko.zst 等）：v168-rocknix 的 defconfig 关掉了 MODULE_COMPRESS，检查内核分支"
fi
log "装模块：$KVER（$(find "$MODULES_DIR/$KVER" -name '*.ko' | wc -l) 个 .ko）"
$SUDO rm -rf "$OVERLAY_BASE/lib/modules/"*
$SUDO cp -r "$MODULES_DIR/$KVER" "$OVERLAY_BASE/lib/modules/"
# depmod 的 -b 是「含 lib/modules 的那个目录」，和 ROCKNIX 的 scripts/image 一样按 overlay 的位置重做一遍
$SUDO depmod -b "$OVERLAY_BASE" "$KVER"

# ---------------------------------------------------------------- 5. WMT 固件 + wmtctl + V168 overlay
# 内核的 WMT 驱动写死从 /etc/firmware/WMT_SOC.cfg 读配置。ROCKNIX 里 /etc/firmware 和 /usr/lib/firmware 都是指向
# /run/kernel-overlays/firmware 的软链，initramfs 的 kernel-overlays-setup 在 switch_root 之前把 SYSTEM 里的
# usr/lib/kernel-overlays/base/lib/firmware/* 软链到那里。所以固件要放进 kernel overlay 的 lib/firmware
# （etc/firmware 是软链，往 etc/firmware 下写东西会落到宿主机上或直接失败）。
log "装 WMT 固件：$(find "$FIRMWARE_DIR" -type f | wc -l) 个文件 -> usr/lib/kernel-overlays/base/lib/firmware"
# cp -r（不带 -p）：文件归 root，权限位照抄；cp -a 会把 CI 用户的 uid 带进 squashfs
$SUDO cp -r "$FIRMWARE_DIR"/* "$OVERLAY_BASE/lib/firmware/"

log "叠 overlay：$OVERLAY_DIR"
$SUDO cp -r "$OVERLAY_DIR"/* "$SYS/"
$SUDO cp "$WMTCTL" "$SYS/usr/sbin/wmtctl"
$SUDO chmod 0755 "$SYS/usr/sbin/wmtctl" "$SYS"/usr/sbin/v168-*.sh "$SYS"/usr/config/autostart/*

# 咪咕手柄中间层（纯 Python3 标准库）：权限、语法与协议/状态机单测在 CI 直接跑，不依赖硬件
log "安装并自检咪咕手柄中间层（v168-migupad）"
$SUDO chmod 0755 "$SYS/usr/lib/v168-migupad/migupad.py"
$SUDO chmod 0644 "$SYS/usr/lib/v168-migupad/migu_proto.py"
[ -e "$SYS/usr/bin/python3" ] || die "SYSTEM 里没有 /usr/bin/python3（咪咕中间层依赖它）"
PYTHONDONTWRITEBYTECODE=1 python3 "${SCRIPT_DIR}/test-migupad.py" "$SYS/usr/lib/v168-migupad"
$SUDO find "$SYS/usr/lib/v168-migupad" -type d -name '__pycache__' -prune -exec rm -rf {} +
# V168 定制 EmulationStation（原生 Switch 大封面首页 + Switch 封面网格列表 + 宽松 Switch 菜单），二进制由 es-custom 分支 CI 编译并核对哈希
PATCHED_ES_SHA256="b54cec34eb37db679061785818ff4fb211298fd51a87d41c43a371269ffce75c"
[ -f "${SCRIPT_DIR}/prebuilt/emulationstation" ] || die "缺少预编译定制 ES 二进制 rocknix/prebuilt/emulationstation"
$SUDO install -m 0755 "${SCRIPT_DIR}/prebuilt/emulationstation" "$SYS/usr/bin/emulationstation"
[ "$(sha256sum "$SYS/usr/bin/emulationstation" | cut -d' ' -f1)" = "$PATCHED_ES_SHA256" ] || die "usr/bin/emulationstation sha256 与已验收的定制 ES 不一致"
# quirk 目录里的脚本必须可执行（ROCKNIX 的约定）；目录名 = 设备树 model，这里核对一遍
QUIRK_DIR="$SYS/usr/lib/autostart/quirks/devices"
DT_MODEL=$(fdtget "$DTB" / model)
[ -d "$QUIRK_DIR/$DT_MODEL" ] || die "overlay 里的 quirk 目录名和设备树 model 不一致：'$DT_MODEL'"
$SUDO chmod 0755 "$QUIRK_DIR/$DT_MODEL"/*
log "设备 quirk 目录：devices/$DT_MODEL（$(ls "$QUIRK_DIR/$DT_MODEL" | tr '\n' ' ')）"

# 服务启用链接（ROCKNIX 的 /etc 是只读 squashfs 的一部分，链接放在 /usr/lib/systemd/system 下）
for ssh_unit in sshd.service openssh.service; do
  if [ -f "$SYS/usr/lib/systemd/system/$ssh_unit" ]; then
    $SUDO mkdir -p "$SYS/usr/lib/systemd/system/multi-user.target.wants"
    $SUDO ln -sfn "../$ssh_unit" "$SYS/usr/lib/systemd/system/multi-user.target.wants/$ssh_unit"
    echo "  启用 SSH 服务：$ssh_unit"
    break
  fi
done
for unit in v168-wmt v168-wifi v168-growfs v168-boot-status v168-cache-log v168-egl-fix v168-bt v168-usb-mode v168-audio-defaults v168-wifi-recover v168-volume-keys v168-migupad; do
  [ -f "$SYS/usr/lib/systemd/system/$unit.service" ] || die "overlay 里缺 $unit.service"
  $SUDO mkdir -p "$SYS/usr/lib/systemd/system/multi-user.target.wants"
  $SUDO ln -sfn "../$unit.service" "$SYS/usr/lib/systemd/system/multi-user.target.wants/$unit.service"
done

# ---------------------------------------------------------------- 6. 默认设置 / 停用危险功能
SETTINGS="$SYS/usr/config/system/configs/system.cfg"
set_default() { # 把默认设置里的某个键改成 V168 的值；键必须原本存在，上游改了名字要在这里报出来
  local key=$1 value=$2
  $SUDO grep -q "^${key}=" "$SETTINGS" || die "默认设置里找不到 $key（上游变了？）"
  $SUDO sed -i "s|^${key}=.*|${key}=${value}|" "$SETTINGS"
  echo "  ${key}=${value}"
}
log "默认设置（usr/config/system/configs/system.cfg）："
set_default system.hostname V168
set_default updates.enabled 0            # 在线更新会用官方 H700 的 KERNEL/SYSTEM 覆盖掉 V168 的模块和配置
set_default wifi.enabled 1               # 本机 wlan0 可用，默认打开
set_default ssh.enabled 1                # USB 网络默认开启，留一个 ssh 进系统的通道（root 密码是 ROCKNIX 的默认值）
set_default system.suspend.enable 0      # 没有做休眠
set_default system.shutdown_delay 0      # 空闲自动关机 / 休眠先关掉，避免第一次试机时莫名断电
set_default system.timezone Asia/Shanghai
set_default system.language zh_CN       # 界面语言：简体中文（EmulationStation 自带 zh_CN 翻译，主题按语言换成 Noto Sans CJK）
set_default wifi.country CN
# H700 镜像默认 gpu.driver 是 libmali（只认 Bifrost），本机 Mali-T720 走 mesa panfrost
if $SUDO grep -q '^gpu.driver=' "$SETTINGS"; then
  $SUDO sed -i 's|^gpu.driver=.*|gpu.driver=panfrost|' "$SETTINGS"
else
  echo 'gpu.driver=panfrost' | $SUDO tee -a "$SETTINGS" >/dev/null
fi
echo "  gpu.driver=panfrost"
if [ -n "$OVERLAY_TARBALL" ]; then
  # 游戏里用触摸手柄覆盖层代替边框装饰：两者在 RetroArch 里是同一个「覆盖层」，只能二选一。
  # ROCKNIX 每次启动游戏都按 bezel / overlayset 这两项重写 RetroArch 的覆盖层设置（setsettings.sh 的 set_overlay）。
  set_default global.bezel none
  echo 'global.overlayset=gamepads/gba_easy_touch/v168-touch.cfg' | $SUDO tee -a "$SETTINGS" >/dev/null
  echo "  global.overlayset=gamepads/gba_easy_touch/v168-touch.cfg"
fi

# RetroArch 自己的菜单（游戏里按快捷键进的那个）不跟着 system.language 走，默认英文、字体里也没有汉字：
# 语言改成简体中文（libretro.h 的 RETRO_LANGUAGE_CHINESE_SIMPLIFIED = 12），ozone 菜单和屏幕提示改用
# 镜像自带的 Noto Sans CJK SC。这份 retroarch.cfg 第一次开机会被拷到 /storage/.config/retroarch/ 成为用户的配置。
RA_CFG="$SYS/usr/config/retroarch/retroarch.cfg"
RA_FONT="/usr/share/fonts/truetype/noto-cjk/NotoSansCJKsc-Regular.otf"
[ -f "$SYS${RA_FONT}" ] || die "镜像里没有中文字体 ${RA_FONT}"
$SUDO grep -q '^user_language = "0"$' "$RA_CFG" || die "retroarch.cfg 里找不到默认的 user_language = \"0\"（上游变了？）"
$SUDO sed -i 's|^user_language = "0"$|user_language = "12"|' "$RA_CFG"
for key in ozone_font xmb_font video_font_path; do
  if $SUDO grep -q "^${key} = " "$RA_CFG"; then
    $SUDO sed -i "s|^${key} = .*|${key} = \"${RA_FONT}\"|" "$RA_CFG"
  else
    echo "${key} = \"${RA_FONT}\"" | $SUDO tee -a "$RA_CFG" >/dev/null
  fi
done
if [ -n "$OVERLAY_TARBALL" ]; then
  # ozone 菜单不认触摸；materialui 是按触屏设计的，覆盖层上的菜单键打开它之后能用手指操作
  if $SUDO grep -q '^menu_driver = ' "$RA_CFG"; then
    $SUDO sed -i 's|^menu_driver = .*|menu_driver = "materialui"|' "$RA_CFG"
  else
    echo 'menu_driver = "materialui"' | $SUDO tee -a "$RA_CFG" >/dev/null
  fi
  echo 'input_overlay_hide_when_gamepad_connected = "true"' | $SUDO tee -a "$RA_CFG" >/dev/null
  echo "  retroarch: menu_driver=materialui，接上手柄时自动隐藏触摸覆盖层"
fi
echo "  retroarch: user_language=12（简体中文），ozone_font / xmb_font / video_font_path = Noto Sans CJK SC"

# ---------------------------------------------------------------- 6b. 社区主题
# ROCKNIX 的 EmulationStation 只扫用户目录（/storage/.config/emulationstation/themes、/storage/roms/themes），
# 不扫 /usr/share/themes；镜像里的主题放后者，设备 quirk（001-device_config）每次开机按清单做软链过去。
# 默认主题设成 Switch 风格的 Alekfull NX。它的系统画面资源有 1080p / 720p / 540p 三档，没选过时 EmulationStation 用
# 第一个声明的那档（1080p）；面板是 1280x720，所以把 720p 那行挪到最前面。这里不去改全局的 ThemeSystemView 设置：
# 别的主题（如 ARTFLIX）也有叫 systemview 的子集但取值不同，留着全局值会让它们的条件变量失效。
THEMES_DIR="$SYS/usr/share/themes"
ES_CFG="$SYS/usr/config/emulationstation/es_settings.cfg"
if [ -n "$THEMES_SRC" ]; then
  [ -d "$THEMES_SRC" ] || die "找不到主题目录：$THEMES_SRC"
  for d in "$THEMES_SRC"/*/; do
    n=$(basename "$d")
    [ -f "$d/theme.xml" ] || die "主题 $n 根目录没有 theme.xml"
  done
  log "装社区主题：$(ls "$THEMES_SRC" | tr '\n' ' ')"
  $SUDO cp -r "$THEMES_SRC"/* "$THEMES_DIR/"
fi
# 默认主题 New-Switch2 使用仓库 themes/New-Switch2 下的定制版本（方便直接 git 修改），覆盖 overlay 里的底本
THEME_REPO_SRC="${SCRIPT_DIR}/../themes/New-Switch2"
if [ -f "$THEME_REPO_SRC/theme.xml" ]; then
  log "使用仓库 themes/New-Switch2 的定制主题"
  $SUDO rm -rf "$THEMES_DIR/New-Switch2"
  $SUDO mkdir -p "$THEMES_DIR/New-Switch2"
  (cd "$THEME_REPO_SRC" && tar cf - --exclude='tools' --exclude='docs' .) | $SUDO tar xf - -C "$THEMES_DIR/New-Switch2"
  # 打包进只读 squashfs 时去掉软链接目标查找歧义（本主题未用外部软链接字体）
fi
[ -f "$THEMES_DIR/$DEFAULT_THEME/theme.xml" ] || die "默认主题 $DEFAULT_THEME 不在主题目录里"
[ -f "$THEMES_DIR/New-Switch2/_inc/views/home.xml" ] || die "缺 New-Switch2 的视图文件"
{ ls "$THEMES_DIR" | grep -v '\.txt$'; } | sort -u | $SUDO tee "$THEMES_DIR/v168-theme-sets.txt" >/dev/null
$SUDO grep -q '^</config>$' "$ES_CFG" || die "es_settings.cfg 里找不到 </config>（上游变了？）"
$SUDO sed -i '/name="ThemeSet"/d; /name="Language"/d; /name="Scraper"/d; /name="ScraperRegion"/d; /name="DisabledManualScrapers"/d; /name="ScrapeVideos"/d; /name="ScrapeManual"/d; /name="CollectionSystemsAuto"/d; /name="UseOSK"/d; /name="EnableSounds"/d; /name="FullScreenMenu"/d; /name="InvertButtons"/d; /name="GamelistViewStyle"/d; /name="ShowHelpPrompts"/d' "$ES_CFG"
# 元数据抓取：国内网络下 TheGamesDB/ArcadeDB 不可达、IGDB 需用户自填 OAuth 密钥，默认只用 ScreenScraper；
# 区域留 AUTO（配合 system.language=zh_CN 自动按中文简介和 cn 国行封面查找）；默认不拉视频和 PDF 说明书避免大文件卡死
# CollectionSystemsAuto=all：ES 的快捷搜索走 SystemData::getSystem("all")，不启用这个合集搜索点了没反应；UseOSK=true：本机没有实体键盘，搜索/输入必须用屏幕键盘；EnableSounds=true：开启导航音效（主题 New-Switch2 的 move/select/open 提示音，首页自绘导航也播放）
$SUDO sed -i "s|^</config>$|\t<string name=\"ThemeSet\" value=\"$DEFAULT_THEME\" />\n\t<string name=\"Language\" value=\"zh_CN\" />\n\t<string name=\"GamelistViewStyle\" value=\"basic\" />\n\t<bool name=\"ShowHelpPrompts\" value=\"true\" />\n\t<string name=\"Scraper\" value=\"ScreenScraper\" />\n\t<string name=\"ScraperRegion\" value=\"\" />\n\t<string name=\"DisabledManualScrapers\" value=\"TheGamesDB;HfsDB;IGDB;ArcadeDB\" />\n\t<bool name=\"ScrapeVideos\" value=\"false\" />\n\t<bool name=\"ScrapeManual\" value=\"false\" />\n\t<string name=\"CollectionSystemsAuto\" value=\"all\" />\n\t<bool name=\"UseOSK\" value=\"true\" />\n\t<bool name=\"EnableSounds\" value=\"true\" />\n\t<string name=\"FullScreenMenu\" value=\"true\" />\n\t<bool name=\"InvertButtons\" value=\"false\" />\n</config>|" "$ES_CFG"
log "默认主题 $DEFAULT_THEME，默认语言 zh_CN："
$SUDO cat "$ES_CFG"

# 手柄模拟摇杆导航映射补齐 + ShanWan Q34 精确 GUID 映射块（升级后的 /storage 由 v168-ui-prefs 补同样的内容）
ES_INPUT="$SYS/usr/config/emulationstation/es_input.cfg"
[ -f "$ES_INPUT" ] || die "缺少 $ES_INPUT"
$SUDO python3 - "$ES_INPUT" <<'PYEOF'
import sys
import xml.etree.ElementTree as ET

p = sys.argv[1]
t = open(p, encoding="utf-8").read()
root = ET.fromstring(t)

ref = None
for c in root.findall("inputConfig"):
    if c.attrib.get("deviceGUID") == "030000005e0400008e02000010010000":
        ref = c
        break

# 检查是否已有精确 1101 块
if ref is not None and 'deviceGUID="030000005e0400008e02000011010000"' not in t:
    lines = []
    for e in ref.findall("input"):
        a = e.attrib
        nm = "hotkey" if a["name"] == "hotkeyenable" else a["name"]
        lines.append('\t\t<input name="%s" type="%s" id="%s" value="%s" />' % (nm, a["type"], a["id"], a["value"]))
    block = ('\t<inputConfig type="joystick" deviceName="Microsoft X-Box 360 pad" '
             'deviceGUID="030000005e0400008e02000011010000">\n'
             + "\n".join(lines) + "\n\t</inputConfig>\n")
    t = t.replace("</inputList>", block + "</inputList>", 1)

import re
def patch_ms(m):
    b = m.group(0)
    if "leftanalogleft" in b:
        return b
    return b.replace("</inputConfig>",
                     '\t\t<input name="leftanalogleft" type="axis" id="0" value="-1" />\n'
                     '\t\t<input name="leftanalogright" type="axis" id="0" value="1" />\n'
                     '\t\t<input name="leftanalogup" type="axis" id="1" value="-1" />\n'
                     '\t\t<input name="leftanalogdown" type="axis" id="1" value="1" />\n'
                     '\t</inputConfig>', 1)

t = re.sub(r'<inputConfig[^>]*deviceName="Microsoft X-Box 360 pad"[^>]*>.*?</inputConfig>', patch_ms, t, flags=re.S)
ET.fromstring(t)
open(p, "w", encoding="utf-8").write(t)
PYEOF

# ---------------------------------------------------------------- 6c. 触摸手柄（RetroArch 的屏幕覆盖层）
# V168 没有 ABXY 和方向键，复古游戏靠 RetroArch 的屏幕覆盖层当虚拟手柄：common-overlays 里的
# gamepads/gba_easy_touch 是按触摸设计的一套（方向键和四个斜角、A/B、L/R/L2/R2、开始、选择、快进、
# 菜单键、切换布局的小图标）。ROCKNIX 的 retroarch-overlays 只装了那个仓库的 borders / ctr / effects /
# keyboards / misc，没带 gamepads，这里从同一个提交把这一个目录取进来。
#
# 原文件 gba_dpad_fix.cfg 里有 16 组带名字的布局（竖屏 / 横屏 / 带摇杆 / 带连发…），RetroArch 默认只用第一组，
# 而第一组是竖屏的；这里把「landscape」那一组抽成单组文件 v168-touch.cfg。切换布局的小图标指向别的组，
# 在单组文件里按了没有反应，不影响使用。
OVERLAY_DIR="$SYS/usr/share/retroarch-overlays/gamepads/gba_easy_touch"
if [ -n "$OVERLAY_TARBALL" ]; then
  [ -f "$OVERLAY_TARBALL" ] || die "找不到 common-overlays 源码包：$OVERLAY_TARBALL"
  got=$(sha256sum "$OVERLAY_TARBALL" | cut -d' ' -f1)
  [ "$got" = "$OVERLAY_SHA256" ] || die "common-overlays 源码包 sha256 不对：期望 $OVERLAY_SHA256，实际 $got"
  $SUDO python3 - "$OVERLAY_TARBALL" "$OVERLAY_DIR" <<'PYOV'
import os, re, sys, tarfile
tarball, dest = sys.argv[1], sys.argv[2]
prefix = "gamepads/gba_easy_touch/"
os.makedirs(dest, exist_ok=True)
with tarfile.open(tarball, "r:gz") as tf:
    for m in tf.getmembers():
        parts = m.name.split("/", 1)
        if len(parts) != 2 or not parts[1].startswith(prefix) or not m.isfile():
            continue
        rel = parts[1][len(prefix):]
        if rel.startswith("src/") or rel in ("export.ps1", "readme.md", "gba.cfg"):
            continue
        out = os.path.join(dest, rel)
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with tf.extractfile(m) as src, open(out, "wb") as dst:
            dst.write(src.read())
        os.chmod(out, 0o644)
lines = open(os.path.join(dest, "gba_dpad_fix.cfg"), encoding="utf-8").read().splitlines()
# 找名字叫 landscape 的那一组（overlayN_*），其余组丢掉
start = next(i for i, l in enumerate(lines) if re.match(r'^overlay\d+_name = "landscape"$', l))
num = re.match(r"^overlay(\d+)_", lines[start]).group(1)
block = []
for l in lines[start:]:
    if l.startswith("overlay%s_" % num):
        block.append(l)
    elif l.strip():
        break
out = ["overlays = 1"] + [re.sub(r"^overlay%s_" % num, "overlay0_", l) for l in block]
open(os.path.join(dest, "v168-touch.cfg"), "w", encoding="utf-8").write("\n".join(out) + "\n")
print("  触摸手柄覆盖层：%d 行，%d 个按键区" % (len(out), sum(1 for l in out if re.match(r"^overlay0_desc\d+ =", l))))
PYOV
  [ -f "$OVERLAY_DIR/v168-touch.cfg" ] && [ -f "$OVERLAY_DIR/img/action_button_A.png" ] || die "触摸手柄覆盖层没有装好"
  log "装触摸手柄覆盖层 -> usr/share/retroarch-overlays/gamepads/gba_easy_touch/v168-touch.cfg"
fi

# EGL 垫片和探测程序（CI 用 aarch64 交叉编译，源码在 rocknix/eglshim/）：EmulationStation 找不到 EGL 配置时用
[ -n "${EGL_DIR:-}" ] || die "缺少 EGL_DIR（EGL 垫片和探测程序所在目录）"
$SUDO install -m 0755 "$EGL_DIR/v168-eglprobe" "$SYS/usr/sbin/v168-eglprobe"
$SUDO install -m 0644 "$EGL_DIR/libv168-eglshim.so.1" "$SYS/usr/lib/libv168-eglshim.so.1"
$SUDO chown 0:0 "$SYS/usr/sbin/v168-eglprobe" "$SYS/usr/lib/libv168-eglshim.so.1"
$SUDO install -m 0755 "$EGL_DIR/v168-btup" "$SYS/usr/sbin/v168-btup"
$SUDO chown 0:0 "$SYS/usr/sbin/v168-btup"

# ArkOS 移植的独立模拟器（Flycast / DraStic）和额外 RetroArch 核心（rocknix/fetch-arkos-emus.sh 下载）
[ -n "${EMUS_DIR:-}" ] || die "缺少 EMUS_DIR（ArkOS 模拟器与核心所在目录）"
[ -f "$EMUS_DIR/flycast/flycast" ] || die "缺少 flycast 二进制"
[ -f "$EMUS_DIR/drastic/drastic" ] || die "缺少 drastic 二进制"
$SUDO mkdir -p "$SYS/usr/lib/v168-emulators"
$SUDO rm -rf "$SYS/usr/lib/v168-emulators/flycast" "$SYS/usr/lib/v168-emulators/drastic"
$SUDO cp -a "$EMUS_DIR/flycast" "$SYS/usr/lib/v168-emulators/flycast"
$SUDO cp -a "$EMUS_DIR/drastic" "$SYS/usr/lib/v168-emulators/drastic"
$SUDO chmod 0755 "$SYS/usr/lib/v168-emulators/flycast/flycast" "$SYS/usr/lib/v168-emulators/drastic/drastic" \
  "$SYS/usr/lib/v168-emulators/drastic/drastic_hotkeys"
$SUDO chown -R 0:0 "$SYS/usr/lib/v168-emulators"
for f in "$EMUS_DIR"/cores/*.so; do
  $SUDO install -m 0755 "$f" "$SYS/usr/lib/libretro/$(basename "$f")"
done
for f in "$EMUS_DIR"/cores/*.info; do
  [ -f "$f" ] || continue
  $SUDO install -m 0644 "$f" "$SYS/usr/lib/libretro/$(basename "$f")"
done
$SUDO chown 0:0 "$SYS/usr/lib/libretro"/*.so

# PortMaster 官方 Mono 运行库放进 squashfs，首次启动 PortMaster 时自动铺到 libs/
[ -f "$EMUS_DIR/runtimes/mono-6.12.0.122-aarch64.squashfs" ] || die "缺少 Mono 运行库 squashfs"
$SUDO mkdir -p "$SYS/usr/share/portmaster-runtimes"
$SUDO install -m 0644 "$EMUS_DIR/runtimes/mono-6.12.0.122-aarch64.squashfs" "$SYS/usr/share/portmaster-runtimes/mono-6.12.0.122-aarch64.squashfs"
$SUDO chown 0:0 "$SYS/usr/share/portmaster-runtimes/mono-6.12.0.122-aarch64.squashfs"

# 把新模拟器和 RetroArch 核心挂进 es_systems.cfg（runemu.sh 对非 retroarch 的 CORE 调 /usr/bin/start_${CORE%-*}.sh）
$SUDO python3 - "$SYS/usr/config/emulationstation/es_systems.cfg" <<'PYEMUS'
import sys, xml.etree.ElementTree as ET

path = sys.argv[1]
tree = ET.parse(path)
root = tree.getroot()
by_name = {}
for sys_el in root.findall("system"):
    nm = sys_el.findtext("name", "")
    if nm and nm not in by_name:
        by_name[nm] = sys_el

def add_standalone(sys_name, emu_name, core_name):
    el = by_name.get(sys_name)
    if el is None:
        print("  提示：es_systems.cfg 没有系统 %s，跳过 %s" % (sys_name, emu_name))
        return
    emus = el.find("emulators")
    if emus is None:
        emus = ET.SubElement(el, "emulators")
    for e in emus.findall("emulator"):
        if e.get("name") == emu_name:
            return
    e = ET.SubElement(emus, "emulator", {"name": emu_name})
    cores = ET.SubElement(e, "cores")
    ET.SubElement(cores, "core").text = core_name
    print("  es_systems.cfg %s 增加模拟器 %s（core %s）" % (sys_name, emu_name, core_name))

add_standalone("nds", "drastic-arkos", "v168_drastic")
add_standalone("dreamcast", "flycast-arkos", "v168_flycast")

CORE_MAP = {
    "psx": ["pcsx_rearmed_neon", "pcsx_rearmed_unai", "pcsx_rearmed_peops"],
    "mame": ["mame2003", "mame2000"],
    "arcade": ["mame2003", "mame2000", "hbneo"],
    "snes": ["snes9x2010"],
    "nes": ["nestopia", "fceumm_mod"],
    "dreamcast": ["flycast2022"],
    "pce": ["beetle-pce-fast", "beetle-pce"],
    "sgx": ["beetle-supergrafx"],
    "wswan": ["mednafen_wswan"],
    "makecode": ["makecode_arcade"],
}
for sys_name, cores in CORE_MAP.items():
    el = by_name.get(sys_name)
    if el is None:
        continue
    emus = el.find("emulators")
    if emus is None:
        continue
    for e in emus.findall("emulator"):
        if e.get("name") == "retroarch":
            cs = e.find("cores")
            if cs is None:
                cs = ET.SubElement(e, "cores")
            have = {c.text for c in cs.findall("core")}
            for c in cores:
                if c not in have:
                    ET.SubElement(cs, "core").text = c

ET.indent(tree, space="	")
tree.write(path, encoding="utf-8", xml_declaration=True)
PYEMUS

# 会在手机上闯祸的命令：换成直接拒绝的桩
for cmd in installtointernal rocknix-update updateabl; do
  f="$SYS/usr/bin/$cmd"
  if [ ! -f "$f" ]; then
    log "注意：这个 ROCKNIX 版本里没有 /usr/bin/$cmd"
  elif head -c 4 "$f" | grep -q '^#!'; then
    log "停用 /usr/bin/$cmd"
    $SUDO cp "$STUBS_DIR/disabled.sh" "$f"
    $SUDO chmod 0755 "$f"
  else
    die "/usr/bin/$cmd 不再是脚本（二进制？），停用方式要改"
  fi
done
# fs-resize 是改分区表的（给 ROCKNIX 自己的 U 盘 / TF 卡镜像用），在手机的分区表上不能跑；mask 掉
$SUDO mkdir -p "$SYS/etc/systemd/system"
$SUDO ln -sfn /dev/null "$SYS/etc/systemd/system/fs-resize.service"

# automount 会把 blkid 认得出的 ext4/fat/ntfs 分区当「游戏盘」挂到 /storage/games：手机 eMMC 上是
# Android 分区和本机自己的 linux 分区，一律跳过（TF 卡照常）。
# 盘号不能写死：插着 TF 卡开机时 eMMC 可能是 mmcblk0 也可能是 mmcblk1（按驱动注册先后编号），
# 所以用 /storage 所在的那个盘当「系统盘」。
AUTOMOUNT="$SYS/usr/bin/automount"
n=$($SUDO grep -c 'ROOTDEV=$(echo ${DEV}' "$AUTOMOUNT" || true)
[ "$n" = 1 ] || die "automount 里定位 ROOTDEV= 的那一行失败（匹配到 $n 处）"
$SUDO python3 - "$AUTOMOUNT" <<'PYAM'
import sys
path = sys.argv[1]
lines = open(path, encoding="utf-8").read().split("\n")
idx = [i for i, l in enumerate(lines) if "ROOTDEV=$(echo ${DEV}" in l]
assert len(idx) == 1, idx
insert = [
    '      SYSDEV=$(awk \'$2 == "/storage" { print $1; exit }\' /proc/mounts)',
    '      SYSDEV=${SYSDEV##*/}',
    '      SYSDEV=${SYSDEV%p*}',
    '      if [ -n "${SYSDEV}" ] && [ "${ROOTDEV}" = "${SYSDEV}" ]; then log $0 "V168: 系统所在的 eMMC（${ROOTDEV}，盘号随 TF 卡有无而变），不当游戏盘。"; continue; fi',
]
lines[idx[0] + 1:idx[0] + 1] = insert
open(path, "w", encoding="utf-8").write("\n".join(lines))
print("  automount：跳过系统盘（" + " ".join(insert).strip()[:60] + "…）")
PYAM
$SUDO grep -q '系统所在的 eMMC' "$AUTOMOUNT" || die "automount 的补丁没有写进去"

# os-release：HW_DEVICE 保持 H700（平台 quirk 和可下载的模拟器包都按它选），只把 CPU 一行改成实话
OSREL="$SYS/etc/os-release"
$SUDO grep -q '^HW_DEVICE="H700"$' "$OSREL" || die "os-release 里的 HW_DEVICE 不是 H700（这个脚本只按 H700 镜像调过）"
$SUDO grep -q '^HW_CPU="Allwinner H700"$' "$OSREL" || die "os-release 里的 HW_CPU 和预期不同"
$SUDO sed -i 's|^HW_CPU=.*|HW_CPU="MediaTek MT6737T (V168, ROCKNIX port)"|' "$OSREL"

# ---------------------------------------------------------------- 6z. 脚本检查
# 变量检查（粗略）：启动路径上的脚本里有没有「用了但没赋值」的变量 —— 官方 initramfs 的 OSNAME 就是这样一个疏漏。
# /etc/profile.d 和 quirk 脚本在运行时会生成赋值，静态分析看不到，所以这里只打印、不判失败，由人判断。
log "变量检查（只打印）：启动路径上的 shell 脚本"
python3 "${SCRIPT_DIR}/check-variables.py" dir "$SYS/etc/profile.d" \
  "$SYS/usr/lib/autostart/common" "$SYS/usr/lib/autostart/quirks/autostart" \
  "$QUIRK_DIR/$DT_MODEL" "$SYS/usr/lib/autostart/quirks/platforms/H700" \
  "$SYS/usr/bin/autostart" "$SYS/usr/bin/es_settings" "$SYS/usr/bin/start_es.sh" \
  "$SYS/usr/bin/runemu.sh" "$SYS/usr/bin/setsettings.sh" "$SYS/usr/bin/usbgadget" \
  "$SYS/usr/lib/sway/sway-config" "$SYS/usr/bin/sway.sh" "$SYS/usr/sbin/kernel-overlays-setup" \
  "$SYS/usr/sbin" 2>&1 | grep -v '^$' || true
# 我们自己写的脚本：正式检查（shellcheck 的 warning 以上）。改坏了就失败，别等刷到机器上才发现。
if command -v shellcheck >/dev/null 2>&1; then
  find "$OVERLAY_DIR" "$STUBS_DIR" -type f \( -name '*.sh' -o -path '*/quirks/devices/*' -o -path '*/autostart/*' -o -name 'service' \) ! -name '*.service' -print0 |
    xargs -0 shellcheck -s sh -S warning -e SC1091 -e SC2034 || die "shellcheck 在我们自己的脚本里报了 warning"
  shellcheck -s sh -S warning -e SC1091 -e SC2034 -e SC2154 "$SYS/usr/sbin/kernel-overlays-setup" 2>&1 | head -20 || true
  log "shellcheck：我们自己的脚本没有 warning"
fi
# 打过补丁的 initramfs：变量检查 + shellcheck（官方脚本的问题只打印）
python3 "${SCRIPT_DIR}/check-variables.py" cpio "$OUT/initramfs.cpio.gz" || true
if command -v shellcheck >/dev/null 2>&1; then
  python3 - "$OUT/initramfs.cpio.gz" "$WORK/init.sh" "${SCRIPT_DIR}/patch-initramfs.py" <<'PYINIT'
import gzip, importlib.util, sys
spec = importlib.util.spec_from_file_location("patch", sys.argv[3]); mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
for name, mode, rmaj, rmin, content in mod.read_newc(gzip.decompress(open(sys.argv[1], "rb").read())):
    if name == "init":
        open(sys.argv[2], "wb").write(content)
PYINIT
  shellcheck -s sh -S error "$WORK/init.sh" 2>&1 | head -20 || true
  echo "  initramfs 的 init：shellcheck -S error 检查完成（有问题会打印在上面）"
fi

# ---------------------------------------------------------------- 7. 重新打 squashfs
# 参数和 ROCKNIX 自己的 scripts/image 一致：zstd、级别 19、1 MiB 块
log "mksquashfs（zstd -$LEVEL，$(nproc) 线程）"
$SUDO mksquashfs "$SYS" "$OUT/SYSTEM" -noappend -no-progress -comp zstd -Xcompression-level "$LEVEL" \
  -b 1048576 -processors "$(nproc)" -no-xattrs >/dev/null
$SUDO chown "$(id -u):$(id -g)" "$OUT/SYSTEM"
unsquashfs -s "$OUT/SYSTEM" | sed -n '2,6p'

# ---------------------------------------------------------------- 8. ext4 镜像 + Android sparse
log "组 ext4 镜像"
# 用 root 建目录和拷文件：mkfs.ext4 -d 会照抄源目录里的属主，用 CI 用户拷的话镜像里的文件就都归它了
ROOT="$WORK/root"
$SUDO mkdir -p "$ROOT/rocknix_flash" "$ROOT/rocknix_storage"
$SUDO cp "$OUT/SYSTEM" "$ROOT/rocknix_flash/SYSTEM"
[ -n "$KERNEL_IMAGE" ] && $SUDO cp "$KERNEL_IMAGE" "$ROOT/rocknix_flash/KERNEL"
cat > "$WORK/README-v168.txt" <<EOF
V168 的 ROCKNIX（移植版）—— 这个分区是 linux 分区（ext4，卷标 ${PART_LABEL}）。

rocknix_flash/SYSTEM   ROCKNIX 用户态（只读 squashfs），开机时被挂成根
rocknix_flash/KERNEL   V168 内核（留档；引导用的是 boot 分区里的 boot-rocknix-v168.img）
rocknix_storage/       ROCKNIX 的 /storage：roms / bios / 存档 / 设置
  把游戏放到 rocknix_storage/roms/<平台>/ 下（也可以插 TF 卡或 U 盘，会被自动挂到 /storage/games）

注意：不要删除 rocknix_flash。刷回 Debian：fastboot flash linux <debian rootfs>.simg
EOF
$SUDO cp "$WORK/README-v168.txt" "$ROOT/README-v168.txt"
SYSTEM_SIZE=$(stat -c%s "$OUT/SYSTEM")
IMG_SIZE=$(( (SYSTEM_SIZE / 1048576 + 320) * 1048576 ))   # SYSTEM + 320 MiB 余量，开机后 v168-growfs 扩满分区
log "镜像大小 $((IMG_SIZE / 1048576)) MiB（SYSTEM $((SYSTEM_SIZE / 1048576)) MiB）"
truncate -s "$IMG_SIZE" "$OUT/rootfs.img"
$SUDO mkfs.ext4 -q -F -L "$PART_LABEL" -m 0 -d "$ROOT" "$OUT/rootfs.img"
$SUDO e2fsck -fn "$OUT/rootfs.img" >/dev/null
for d in / /rocknix_flash; do
  $SUDO debugfs -R "ls -l $d" "$OUT/rootfs.img" 2>/dev/null | tail -n +2 | sed 's/^/  /'
done
$SUDO chown "$(id -u):$(id -g)" "$OUT/rootfs.img"
mv "$OUT/rootfs.img" "$OUT/v168-rocknix-rootfs.img"
python3 "${CI_ROOT}/tools/raw2simg.py" "$OUT/v168-rocknix-rootfs.img" "$OUT/v168-rocknix-rootfs.simg"
rm -f "$OUT/v168-rocknix-rootfs.img"

# ---------------------------------------------------------------- 9. 自检
log "自检（对着 squashfs 和 simg）"
LIST="$WORK/system.listing"
unsquashfs -ll "$OUT/SYSTEM" > "$LIST"
# check <描述> <命令…>：命令成功才算过；check_not 相反。都直接调函数，不再嵌 sh -c（外层脚本开着 set -u）
check_not() {
  local desc=$1; shift
  if "$@"; then echo "  FAIL $desc" >&2; exit 1; fi
  echo "  OK   $desc"
}
has_other_kver_modules() { grep 'lib/modules/[^/]*/modules.dep$' "$1" | grep -v "lib/modules/$KVER/" | grep -q .; }
has_please_resize_me() { grep -q 'please_resize_me' "$1"; }
es_cfg_has_default_theme() { $SUDO grep -q "<string name=\"ThemeSet\" value=\"$DEFAULT_THEME\" />" "$ES_CFG"; }
es_cfg_invert_buttons_false() {
  $SUDO python3 - "$ES_CFG" "$SYS/usr/config/emulationstation/es_input.cfg" <<'PYEOF'
import sys
import xml.etree.ElementTree as ET

s = ET.parse(sys.argv[1]).getroot()
inv = [e.attrib.get("value") for e in s.findall("bool") if e.attrib.get("name") == "InvertButtons"]
assert inv == ["false"], ("InvertButtons", inv)

r = ET.parse(sys.argv[2]).getroot()
guids = {c.attrib.get("deviceGUID"): c for c in r.findall("inputConfig")}
assert "030000005e0400008e02000011010000" in guids
for g in ("030000005e0400008e02000011010000", "030000005e0400008e02000014010000"):
    names = {e.attrib["name"] for e in guids[g].findall("input")}
    for req in ("leftanalogleft", "leftanalogright", "leftanalogup", "leftanalogdown"):
        assert req in names, (g, req)
PYEOF
}
switch_theme_ok() {
  [ -f "$THEMES_DIR/New-Switch2/theme.xml" ] && [ -f "$THEMES_DIR/New-Switch2/_inc/views/home.xml" ] && \
  [ -f "$SYS/usr/share/fonts/truetype/noto-cjk/NotoSansCJKsc-Regular.otf" ] && \
  grep -q 'New-Switch2' "$THEMES_DIR/v168-theme-sets.txt" && \
  $SUDO grep -q '<string name="Language" value="zh_CN" />' "$ES_CFG" && \
  grep -q 'name="swbar1"' "$THEMES_DIR/New-Switch2/_inc/components/system.xml" && \
  grep -q 'NotoSansCJKsc-Regular.otf' "$THEMES_DIR/New-Switch2/_inc/components/common.xml"
}
overlay_images_present() {
  local img
  $SUDO grep -o 'img/[A-Za-z0-9_.-]*[.]png' "$SYS/usr/share/retroarch-overlays/gamepads/gba_easy_touch/v168-touch.cfg" | sort -u | \
    while read -r img; do
      grep -q "gamepads/gba_easy_touch/$img$" "$LIST" || { echo "缺 $img" >&2; return 1; }
    done
}
touch_defaults_present() {
  $SUDO grep -q '^global.bezel=none$' "$SETTINGS" && $SUDO grep -q '^global.overlayset=gamepads/gba_easy_touch/v168-touch.cfg$' "$SETTINGS"
}
ra_menu_is_touch_friendly() { $SUDO grep -q '^menu_driver = "materialui"$' "$RA_CFG"; }
ra_cfg_is_chinese() { $SUDO grep -q '^user_language = "12"$' "$RA_CFG" && $SUDO grep -q "^ozone_font = \"${RA_FONT}\"" "$RA_CFG"; }
has_x86_compat_stack() {
  grep -q '/usr/bin/box64$' "$1" && grep -q '/usr/bin/box86$' "$1" && grep -q 'etc/binfmt.d/box64.conf$' "$1"
}
has_all_v168_units() {
  grep -q 'multi-user.target.wants/v168-wmt.service' "$1" && \
  grep -q 'multi-user.target.wants/v168-wifi.service' "$1" && \
  grep -q 'multi-user.target.wants/v168-growfs.service' "$1" && \
  grep -q 'multi-user.target.wants/v168-boot-status.service' "$1" && \
  grep -q 'multi-user.target.wants/v168-cache-log.service' "$1" && \
  grep -q 'multi-user.target.wants/v168-egl-fix.service' "$1" && \
  grep -q 'usr/lib/libv168-eglshim.so.1$' "$1" && grep -q 'usr/sbin/v168-eglprobe$' "$1" && \
  grep -q 'usr/sbin/v168-egl-fix.sh$' "$1" && \
  grep -q 'usr/config/autostart/v168-rotation$' "$1" && \
  grep -q 'usr/config/autostart/v168-usb-network$' "$1" && \
  grep -q 'systemd/system/v168-bt.service$' "$1" && grep -q 'usr/sbin/v168-bt-up.sh$' "$1" && \
  grep -q 'usr/sbin/v168-btup$' "$1" && \
  grep -q 'multi-user.target.wants/v168-usb-mode.service' "$1" && \
  grep -q 'systemd/system/v168-usb-mode.service$' "$1" && grep -q 'usr/sbin/v168-usb-mode.sh$' "$1" && \
  grep -q 'usr/lib/udev/rules.d/99-v168-usb.rules$' "$1"
}
has_status_service() {
  grep -q 'systemd/system/v168-boot-status.service$' "$1" && grep -q 'usr/sbin/v168-boot-status.sh$' "$1" && \
  grep -q 'systemd/system/v168-cache-log.service$' "$1" && grep -q 'usr/sbin/v168-cache-log.sh$' "$1"
}
has_migupad() {
  grep -q 'usr/lib/v168-migupad/migupad.py$' "$1" && \
  grep -q 'usr/lib/v168-migupad/migu_proto.py$' "$1" && \
  ! grep -q 'usr/lib/v168-migupad/__pycache__' "$1" && \
  grep -q 'usr/sbin/v168-migupad.sh$' "$1" && \
  grep -q 'systemd/system/v168-migupad.service$' "$1" && \
  grep -q 'multi-user.target.wants/v168-migupad.service' "$1"
}
initramfs_has_markers() {
  gzip -dc "$OUT/initramfs.cpio.gz" | grep -a 'v168-initramfs: ${BOOT_STEP} done' >/dev/null && \
    ! gzip -dc "$OUT/initramfs.cpio.gz" | grep -a '    load_splash \\' >/dev/null
}
check "squashfs 里有本内核的模块目录 usr/lib/kernel-overlays/base/lib/modules/$KVER/modules.dep" \
  grep -q "kernel-overlays/base/lib/modules/$KVER/modules.dep$" "$LIST"
check_not "squashfs 里没有别的内核版本的模块目录" has_other_kver_modules "$LIST"
check "squashfs 里有 V168 设备 quirk 目录" grep -q "quirks/devices/$DT_MODEL/" "$LIST"
check "squashfs 里有 WMT 固件 usr/lib/kernel-overlays/base/lib/firmware/WMT_SOC.cfg（/etc/firmware 运行时指到这里）" \
  grep -q "kernel-overlays/base/lib/firmware/WMT_SOC.cfg$" "$LIST"
check "squashfs 里 /etc/firmware 是指向 /usr/lib/firmware 的软链" grep -q 'etc/firmware -> /usr/lib/firmware$' "$LIST"
check "squashfs 里有 v168-wmt / v168-wifi / v168-growfs / v168-boot-status 的启用链接" has_all_v168_units "$LIST"
check "squashfs 里有 v168-boot-status / v168-cache-log / v168-egl-fix 服务与脚本，以及 EGL 垫片库和探测程序" has_status_service "$LIST"
check "squashfs 里有咪咕手柄中间层守护、启动脚本与已启用的 v168-migupad.service（且无 __pycache__）" has_migupad "$LIST"
check_not "squashfs 里没有 .please_resize_me（它会让 ROCKNIX 去改分区表）" has_please_resize_me "$LIST"
check "正常镜像的 initramfs 带屏幕进度行（v168-initramfs），且不再清屏画图标" initramfs_has_markers
initramfs_has_cache_log() { gzip -dc "$OUT/initramfs.cpio.gz" | grep -a 'PARTNAME=cache' >/dev/null; }
check "正常镜像的 initramfs 会把日志写进 cache 分区" initramfs_has_cache_log
# 中文界面：EmulationStation 的 zh_CN 翻译、给它生成系统 locale 用的 zh_CN locale 数据、中文字体
check "squashfs 里有 EmulationStation 的简体中文翻译 usr/config/locale/zh_CN/LC_MESSAGES/emulationstation2.mo" \
  grep -q "usr/config/locale/zh_CN/LC_MESSAGES/emulationstation2.mo$" "$LIST"
check "squashfs 里有 zh_CN 的 locale 数据（es_settings 第一次开机要用 localedef 生成）" \
  grep -q "usr/share/i18n/locales/zh_CN$" "$LIST"
check "squashfs 里有中文字体 NotoSansCJKsc-Regular.otf" grep -q "noto-cjk/NotoSansCJKsc-Regular.otf$" "$LIST"
check "squashfs 里有 usr/config/retroarch/retroarch.cfg" grep -q "usr/config/retroarch/retroarch.cfg$" "$LIST"
check "retroarch.cfg 已改成简体中文" ra_cfg_is_chinese
# 主题：Art Book Next 已内置，而且语言是 zh 时换成中文字体（主题的 fonts.xml 里有 lang="zh" 一段）
check "squashfs 里内置了 PortMaster Mono 运行库（usr/share/portmaster-runtimes）" grep -q "usr/share/portmaster-runtimes/mono-6.12.0.122-aarch64.squashfs$" "$LIST"
check "squashfs 里有 ArkOS Flycast / DraStic 与启动脚本及 USB OTG 模式服务" sh -c 'grep -q "usr/lib/v168-emulators/flycast/flycast$" "$1" && grep -q "usr/lib/v168-emulators/drastic/drastic$" "$1" && grep -q "usr/bin/start_v168_flycast.sh$" "$1" && grep -q "usr/bin/start_v168_drastic.sh$" "$1" && grep -q "systemd/system/v168-usb-mode.service$" "$1" && grep -q "systemd/system/v168-audio-defaults.service$" "$1" && grep -q "usr/share/alsa/ucm2/conf.d/mt6735-mt6328/mt6735-mt6328.conf$" "$1"' _ "$LIST"
check "squashfs 里有 Switch 底栏图标素材、用户头像与 USB OTG 模式服务启用链接" sh -c 'grep -q "themes/New-Switch2/_inc/bar/bar6-power.png$" "$1" && grep -q "themes/New-Switch2/_inc/images/ns-user.png$" "$1" && grep -q "multi-user.target.wants/v168-usb-mode.service" "$1"' _ "$LIST"
check_not "squashfs 里没有旧的 USB 网络/串口/角色守护（RNDIS、v168-usb-role-guard、010-usb_network）" sh -c 'grep -q "v168-rndis\|v168-usb-role-guard\|quirks/devices/V168 (minimal)/010-usb_network" "$1"' _ "$LIST"
check "squashfs 里内置了主题 es-theme-art-book-next" grep -q "themes/es-theme-art-book-next/theme.xml$" "$LIST"
$SUDO grep -q 'lang="zh"' "$SYS/usr/share/themes/es-theme-art-book-next/fonts.xml" \
  || die "主题 fonts.xml 里没有 lang=\"zh\" 的字体设置（上游变了？）"
echo "  OK   主题 fonts.xml 在中文下改用 Noto Sans CJK"
# 触摸手柄：覆盖层文件和图片在，默认设置指向它，RetroArch 菜单能触摸
if [ -n "$OVERLAY_TARBALL" ]; then
  check "squashfs 里有触摸手柄覆盖层 usr/share/retroarch-overlays/gamepads/gba_easy_touch/v168-touch.cfg" \
    grep -q "retroarch-overlays/gamepads/gba_easy_touch/v168-touch.cfg$" "$LIST"
  check "覆盖层引用的按键图片都在" overlay_images_present
  check "默认设置里 global.bezel=none、global.overlayset 指向触摸手柄" touch_defaults_present
  check "retroarch.cfg 的菜单是 materialui" ra_menu_is_touch_friendly
fi
# 社区主题：每个主题目录都在、清单文件在、默认主题已写进 es_settings.cfg
if [ -n "$THEMES_SRC" ]; then
  for n in $(ls "$THEMES_SRC"); do
    check "squashfs 里有社区主题 $n" grep -q "themes/$n/theme.xml$" "$LIST"
  done
  check "squashfs 里有内置主题清单 usr/share/themes/v168-theme-sets.txt" grep -q "themes/v168-theme-sets.txt$" "$LIST"
check "es_settings.cfg 的默认主题是 $DEFAULT_THEME" es_cfg_has_default_theme
check "New-Switch2 主题与中文字体就位，默认语言 zh_CN" switch_theme_ok
fi
check "ES 手柄映射默认 InvertButtons=false（物理 A 确认、物理 B 返回）且不改 es_input.cfg" es_cfg_invert_buttons_false
# Port 游戏：PortMaster 的安装包和工具都在镜像里（端口游戏本身要从网络下载）
check "squashfs 里有 PortMaster 安装包 usr/config/PortMaster/release/PortMaster.zip" \
  grep -q "usr/config/PortMaster/release/PortMaster.zip$" "$LIST"
check "squashfs 里有 PortMaster 启动脚本 /usr/bin/start_portmaster.sh" grep -q "usr/bin/start_portmaster.sh$" "$LIST"
check "squashfs 里有 x86 游戏的转译层 box64 / box86（binfmt 已登记）" has_x86_compat_stack "$LIST"
python3 - "$OUT/v168-rocknix-rootfs.simg" "$IMG_SIZE" <<'PY'
import struct, sys
simg, want = sys.argv[1], int(sys.argv[2])
with open(simg, "rb") as f:
    hdr = f.read(28)
magic, major, minor, fhs, chs, blk, total_blks, total_chunks, csum = struct.unpack("<IHHHHIIII", hdr)
assert magic == 0xED26FF3A and blk == 4096, (hex(magic), blk)
assert total_blks * blk == want, (total_blks * blk, want)
print("  OK   simg 头：total_blks=%d × 4096 = %d 字节，%d 个 chunk" % (total_blks, want, total_chunks))
PY

{
  echo "# V168 ROCKNIX rootfs（移植版）"
  echo "rocknix_release=$RRELEASE"
  echo "rocknix_package=$(basename "$TAR_FILE")"
  echo "rocknix_package_sha256=$(sha256sum "$TAR_FILE" | cut -d' ' -f1)"
  echo "base_device=H700（os-release 的 HW_DEVICE 保持 H700：平台 quirk 与可下载的模拟器包按它选）"
  echo "kernel_release=$KVER"
  echo "modules=$(find "$MODULES_DIR/$KVER" -name '*.ko' | wc -l)"
  echo "dt_model=$DT_MODEL"
[ -n "$OVERLAY_TARBALL" ] && echo "debug_channels=屏幕进度行 + 日志写 cache 分区（/cache/v168/boot.log）+ v168-boot-status（界面 5 分钟没起来时显示诊断信息）；USB 不再提供 RNDIS 网络/CDC-ACM 串口"
echo "touch_overlay=usr/share/retroarch-overlays/gamepads/gba_easy_touch/v168-touch.cfg（RetroArch 屏幕虚拟手柄）"
if [ -n "$THEMES_SRC" ]; then echo "themes=$(ls "$THEMES_SRC" | tr "\n" " ")"; echo "default_theme=$DEFAULT_THEME（Batocera 同款组件兼容已核对，中文走 Noto CJK 字体）"; fi
  echo "partition_layout=linux 分区（ext4，卷标 $PART_LABEL）：rocknix_flash/SYSTEM + rocknix_storage/"
  echo "kernel_cmdline=boot=FOLDER=LABEL=$PART_LABEL disk=FOLDER=LABEL=$PART_LABEL ..."
  for f in initramfs.cpio.gz SYSTEM v168-rocknix-rootfs.simg; do
    [ -f "$OUT/$f" ] && echo "$f size=$(stat -c%s "$OUT/$f") sha256=$(sha256sum "$OUT/$f" | cut -d' ' -f1)"
  done
} | tee "$OUT/rocknix-rootfs-info.txt"

log "完成：$OUT"
