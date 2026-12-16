#!/usr/bin/env bash
# 构建 V168 rescue initramfs（initramfs.cpio.gz）
#
# 做法：只「下载 + 校验 + 解包 + 组装」，不编译任何代码、不需要交叉工具链，
# 因此在 GitHub Actions runner 和本地都能跑（本地也允许跑——这不违反
# 「禁止在本地编译内核」的约定，因为这里一个编译器都不调用）。
#
# 组件来源全部是 Alpine Linux aarch64 官方仓库的 apk（固定版本 + 固定 sha256）：
#   busybox-static（静态 busybox）、parted（动态，配 musl 与其依赖库）。
# 依赖闭包用 initfs/elfcheck.py 在打包前静态校验（不执行 aarch64 代码）。
#
# 用法：
#   initfs/build.sh [--out DIR] [--work DIR] [--cache DIR] [--mirror URL] [--keep-work]
#
#   --out DIR      产物输出目录（默认 <仓库>/out）
#   --work DIR     组装临时目录（默认 $TMPDIR/v168-initfs-build）
#   --cache DIR    apk 下载缓存（默认 $XDG_CACHE_HOME/v168-initfs 或 ~/.cache/v168-initfs）
#   --mirror URL   Alpine 仓库地址（默认 dl-cdn.alpinelinux.org；可用 ALPINE_MIRROR 覆盖）
#   --keep-work    保留组装目录，便于排查
#
# 产物：
#   <out>/initramfs.cpio.gz   内核 initramfs（gzip 压缩的 cpio newc）
#   <out>/initfs-info.txt     组件版本 / sha256 / 产物校验值
#
# 依赖：bash、curl、tar、gzip、sha256sum（或 shasum）、python3（标准库）。
# 可复现：cpio 由 initfs/mkcpio.py 确定性生成（固定 mtime/uid/gid + 排序），
#         gzip 用 -n（不写时间戳与文件名），同样的输入得到同样的字节。
set -euo pipefail
umask 022

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)

OUT=$REPO/out
WORK=${TMPDIR:-/tmp}/v168-initfs-build
CACHE=${V168_INITFS_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/v168-initfs}
MIRROR=${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine/v3.22/main/aarch64}
KEEP_WORK=0

usage() { sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
die()   { printf 'build.sh: 错误：%s\n' "$*" >&2; exit 1; }
info()  { printf '[initfs] %s\n' "$*"; }
warn()  { printf '[initfs][warn] %s\n' "$*" >&2; }

while [ $# -gt 0 ]; do
    case $1 in
        --out)   OUT=$2; shift 2 ;;
        --work)  WORK=$2; shift 2 ;;
        --cache) CACHE=$2; shift 2 ;;
        --mirror) MIRROR=$2; shift 2 ;;
        --keep-work) KEEP_WORK=1; shift ;;
        -h|--help) usage 0 ;;
        *) die "未知参数：$1（--help 查看用法）" ;;
    esac
done

# ---------------------------------------------------------------- 固定组件清单
# 版本 + sha256 一起钉死：Alpine 仓库滚动更新不影响构建，改版本必须同时改 sha256。
ALPINE_RELEASE=v3.22
PKG_BUSYBOX=busybox-static-1.37.0-r21
SHA_BUSYBOX=0abd6363fa000084690b08e3df5500c3ea890a641d6807666c06ad2b0fa60541
PKG_MUSL=musl-1.2.5-r13
SHA_MUSL=d616c430bcbe0bf452b7f6ea2669f2cad14e85644a7599f4f495115d021742ef
PKG_PARTED=parted-3.6-r2
SHA_PARTED=78ca87a06cdea79369b57def3e6a100d82ad5d250d651b153791f813754daafe
PKG_LIBBLKID=libblkid-2.41.6-r1
SHA_LIBBLKID=76a8fbfae2ab5ff50c7f30e22812c403a2d9375de85a0a0f2c288ab906d24fb4
PKG_LIBUUID=libuuid-2.41.6-r1
SHA_LIBUUID=24e944e8270c0626a0c2083bcdd4f3ee636923ca1f86fc32caa22c5462ce26b9
PKG_LIBECONF=libeconf-0.6.3-r0
SHA_LIBECONF=cdd4311aff72d53056134468b68a68f22829f995627b434d2f88960884319de9
PKG_READLINE=readline-8.2.13-r1
SHA_READLINE=334af29dbf6b5a71a87af4d6a58e2967a8f711a51d00093de0e1498daf83ceb2
PKG_LIBNCURSESW=libncursesw-6.5_p20250503-r0
SHA_LIBNCURSESW=419b375e8a4345e7172b1f0f3a3c57db61374f5408cdb875d9e860bd4c243aca
PKG_DEVMAPPER=device-mapper-libs-2.03.32-r0
SHA_DEVMAPPER=62760ef303a954e7980bf17f794e82cc045993caf693025948a0101154271733
PKG_TERMINFO=ncurses-terminfo-base-6.5_p20250503-r0
SHA_TERMINFO=3d37403e0b5ab9eb0c1ce269444e4a385faec9fe6af452c1c6956806b13d2bd6

PKGS=(
    "$PKG_BUSYBOX"      "$SHA_BUSYBOX"
    "$PKG_MUSL"         "$SHA_MUSL"
    "$PKG_PARTED"       "$SHA_PARTED"
    "$PKG_LIBBLKID"     "$SHA_LIBBLKID"
    "$PKG_LIBUUID"      "$SHA_LIBUUID"
    "$PKG_LIBECONF"     "$SHA_LIBECONF"
    "$PKG_READLINE"     "$SHA_READLINE"
    "$PKG_LIBNCURSESW"  "$SHA_LIBNCURSESW"
    "$PKG_DEVMAPPER"    "$SHA_DEVMAPPER"
    "$PKG_TERMINFO"     "$SHA_TERMINFO"
)

# busybox applet 符号链接（build.sh 组装时预装；init 启动后还会尝试
# `busybox --install -s` 补齐其余 applet）。任务要求的那批全在列表里。
APPLETS="sh ash ls cat cp mv rm mkdir rmdir ln echo printf sleep sync mount umount \
df du ps kill killall dmesg free uname uptime date id ifconfig ip udhcpc route ping \
vi sed awk grep find xargs head tail wc sort cut tr tar gzip gunzip zcat dd mdev \
blkid fdisk sfdisk lsblk insmod rmmod modprobe lsmod switch_root setsid getty clear \
hexdump od stat touch chmod chown mknod mountpoint pivot_root more less wget nc \
reboot poweroff halt"

# ---------------------------------------------------------------- 工具函数

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d' ' -f1
    else
        die "找不到 sha256sum / shasum"
    fi
}

fetch_apk() {
    # $1=包名（含版本）  $2=期望 sha256
    local pkg=$1 want=$2 apk=$CACHE/$1.apk url=$MIRROR/$1.apk attempt
    mkdir -p "$CACHE"
    if [ -s "$apk" ]; then
        if [ "$(sha256_of "$apk")" = "$want" ]; then
            info "缓存命中：$pkg"
            return 0
        fi
        warn "缓存里的 $pkg sha256 不符，重新下载"
        rm -f "$apk"
    fi
    for attempt in 1 2 3; do
        info "下载 $url（第 $attempt 次）"
        if curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$apk.part" "$url"; then
            mv "$apk.part" "$apk"
            break
        fi
        rm -f "$apk.part"
        sleep 3
    done
    [ -s "$apk" ] || die "下载失败：$url（检查网络；国内可 --mirror https://mirrors.tuna.tsinghua.edu.cn/alpine/$ALPINE_RELEASE/main/aarch64）"
    local got
    got=$(sha256_of "$apk")
    [ "$got" = "$want" ] || die "sha256 校验失败：$pkg 期望 $want 实际 $got"
}

need() { [ -e "$1" ] || die "解包结果缺少文件：$1（apk 内容与预期不符）"; }

inst() {
    # $1=src  $2=dest  $3=mode
    need "$1"
    mkdir -p "$(dirname "$2")"
    cp "$1" "$2"
    chmod "$3" "$2"
}

link() { # $1=link 名  $2=目标
    mkdir -p "$(dirname "$1")"
    ln -sfn "$2" "$1"
}

# ---------------------------------------------------------------- 准备目录

rm -rf "$WORK"
EX=$WORK/extract
ROOT=$WORK/rootfs
mkdir -p "$EX" "$ROOT" "$OUT"

# ---------------------------------------------------------------- 下载 + 解包

i=0
while [ $i -lt ${#PKGS[@]} ]; do
    pkg=${PKGS[$i]}
    want=${PKGS[$((i + 1))]}
    fetch_apk "$pkg" "$want"
    mkdir -p "$EX/$pkg"
    # apk 是带 PAX 扩展头的 tar.gz，会打印大量 "Ignoring unknown extended header
    # keyword 'APK-TOOLS.checksum.SHA1'"；这里静默掉，靠后面的 need/elfcheck 兜底。
    tar -xzf "$CACHE/$pkg.apk" -C "$EX/$pkg" 2>/dev/null || die "解包失败：$CACHE/$pkg.apk"
    i=$((i + 2))
done

# ---------------------------------------------------------------- 组装 rootfs

info "组装 rootfs：$ROOT"
mkdir -p "$ROOT"/{bin,sbin,lib,usr/bin,usr/sbin,usr/lib,etc,proc,sys,dev,tmp,run,mnt,root,dev/pts}

# 1) busybox（静态，Alpine busybox-static）
inst "$EX/$PKG_BUSYBOX/bin/busybox.static" "$ROOT/bin/busybox" 0755
for a in $APPLETS; do
    link "$ROOT/bin/$a" busybox
done

# 2) musl 动态加载器（parted 及其库依赖它）
inst "$EX/$PKG_MUSL/lib/ld-musl-aarch64.so.1" "$ROOT/lib/ld-musl-aarch64.so.1" 0755
link "$ROOT/lib/libc.musl-aarch64.so.1" ld-musl-aarch64.so.1

# 3) parted + 依赖闭包（都是 Alpine aarch64 动态库，soname 由 elfcheck 校验）
inst "$EX/$PKG_PARTED/usr/sbin/parted" "$ROOT/sbin/parted" 0755
inst "$EX/$PKG_PARTED/usr/lib/libparted.so.2.0.5" "$ROOT/usr/lib/libparted.so.2.0.5" 0755
link "$ROOT/usr/lib/libparted.so.2" libparted.so.2.0.5

inst "$EX/$PKG_LIBBLKID/usr/lib/libblkid.so.1.1.0" "$ROOT/usr/lib/libblkid.so.1.1.0" 0755
link "$ROOT/usr/lib/libblkid.so.1" libblkid.so.1.1.0

inst "$EX/$PKG_LIBUUID/usr/lib/libuuid.so.1.3.0" "$ROOT/usr/lib/libuuid.so.1.3.0" 0755
link "$ROOT/usr/lib/libuuid.so.1" libuuid.so.1.3.0

inst "$EX/$PKG_LIBECONF/usr/lib/libeconf.so.0.6.2" "$ROOT/usr/lib/libeconf.so.0.6.2" 0755
link "$ROOT/usr/lib/libeconf.so.0" libeconf.so.0.6.2

inst "$EX/$PKG_READLINE/usr/lib/libreadline.so.8.2" "$ROOT/usr/lib/libreadline.so.8.2" 0755
link "$ROOT/usr/lib/libreadline.so.8" libreadline.so.8.2

inst "$EX/$PKG_LIBNCURSESW/usr/lib/libncursesw.so.6.5" "$ROOT/usr/lib/libncursesw.so.6.5" 0755
link "$ROOT/usr/lib/libncursesw.so.6" libncursesw.so.6.5

inst "$EX/$PKG_DEVMAPPER/usr/lib/libdevmapper.so.1.02" "$ROOT/usr/lib/libdevmapper.so.1.02" 0755

# 4) 终端数据库（parted 链到 readline/ncurses，缺 terminfo 时交互模式会报错）
need "$EX/$PKG_TERMINFO/etc/terminfo"
cp -a "$EX/$PKG_TERMINFO/etc/terminfo" "$ROOT/etc/"

# 5) WMT/WiFi/BT/GPS：固件（内核按 /vendor/firmware 路径读）+ 原厂用户态
#    固件来源：v168-ci/artifacts/wmt/firmware（从原机 system.img 的 /system/etc/firmware 提取，
#    内核 WMT 读 WMT_SOC.cfg、WLAN gen2 读 WIFI_RAM_CODE_6735，路径都是 /vendor/firmware/）。
#    用户态 wmt_loader/6620_launcher 是 Android bionic 程序（PT_INTERP=/system/bin/linker），
#    在 musl initramfs 里不能执行，只作为「原厂参考 + 后续 bionic 环境/内核侧 fallback 的素材」；
#    因此 elfcheck 对 /system/bin 加 --skip，避免把 bionic 依赖当成 musl 缺失。
WMT_SRC=$REPO/artifacts/wmt
if [ -d "$WMT_SRC/firmware" ]; then
    mkdir -p "$ROOT/vendor/firmware"
    cp -a "$WMT_SRC/firmware/." "$ROOT/vendor/firmware/"
    chmod -R a+r "$ROOT/vendor/firmware"
    info "WMT 固件：$(find "$ROOT/vendor/firmware" -type f | wc -l) 个文件 -> /vendor/firmware"
fi
if [ -d "$WMT_SRC/bin" ]; then
    mkdir -p "$ROOT/system/bin" "$ROOT/system/lib"
    for f in wmt_loader 6620_launcher; do
        if [ -f "$WMT_SRC/bin/$f" ]; then
            cp "$WMT_SRC/bin/$f" "$ROOT/system/bin/$f"
            chmod 0755 "$ROOT/system/bin/$f"
        fi
    done
    cat > "$ROOT/system/bin/README-wmt" <<'EOF'
原厂 WMT 用户态（wmt_loader / 6620_launcher）是 Android bionic 程序，
PT_INTERP=/system/bin/linker，在 musl initramfs 中不可执行。
它们随镜像保留只作参考；WMT 的 bring-up 计划改由内核侧 fallback
（自动识别 SOC chipid + 内核直接加载 patch/firmware）完成，见
v168-ci/docs/5-wmt-port.md 的「用户态替代方案」。
EOF
    info "WMT 用户态：/system/bin/{wmt_loader,6620_launcher}（bionic，仅占位）"
fi

# 6) WMT 用户态 wmtctl（Go 静态二进制，由 CI 的 Go 构建步骤产出；未提供则跳过）
if [ -n "${WMTCTL_BIN:-}" ] && [ -f "${WMTCTL_BIN}" ]; then
    inst "$WMTCTL_BIN" "$ROOT/sbin/wmtctl" 0755
    info "WMT 用户态：/sbin/wmtctl（Go arm64 静态，$(stat -c%s "$WMTCTL_BIN" 2>/dev/null || echo '?') 字节）"
fi

# 7) /init（PID 1）
need "$HERE/init"
cp "$HERE/init" "$ROOT/init"
chmod 0755 "$ROOT/init"

# 8) 静态校验：aarch64 ELF + 依赖齐全（不执行目标代码；/system/bin 是 bionic 占位，跳过）
info "校验 ELF 架构与依赖"
python3 "$HERE/elfcheck.py" --skip system/bin "$ROOT" || die "ELF 依赖校验失败（见上面的明细）"

# ---------------------------------------------------------------- 打包

SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-0}
export SOURCE_DATE_EPOCH

info "打包 cpio newc + gzip -9 -n"
python3 "$HERE/mkcpio.py" "$ROOT" > "$OUT/initramfs.cpio"
gzip -9 -n -c "$OUT/initramfs.cpio" > "$OUT/initramfs.cpio.gz"
rm -f "$OUT/initramfs.cpio"

[ -s "$OUT/initramfs.cpio.gz" ] || die "initramfs.cpio.gz 生成失败"

# ---------------------------------------------------------------- 报告

{
    echo "# V168 rescue initfs 构建信息"
    echo "initfs_version=0.1.0"
    echo "alpine_release=$ALPINE_RELEASE"
    echo "mirror=$MIRROR"
    echo "source_date_epoch=$SOURCE_DATE_EPOCH"
    echo "initramfs_size=$(stat -c%s "$OUT/initramfs.cpio.gz")"
    echo "initramfs_sha256=$(sha256_of "$OUT/initramfs.cpio.gz")"
    echo
    echo "# 组件（Alpine aarch64 apk，版本+sha256 钉死）"
    i=0
    while [ $i -lt ${#PKGS[@]} ]; do
        echo "apk ${PKGS[$i]} sha256=${PKGS[$((i + 1))]}"
        i=$((i + 2))
    done
    echo
    echo "# 镜像内文件（cpio 条目顺序）"
    python3 "$HERE/mkcpio.py" "$ROOT" --list 2>/dev/null
} > "$OUT/initfs-info.txt"

info "完成：$OUT/initramfs.cpio.gz（$(stat -c%s "$OUT/initramfs.cpio.gz") 字节）"
info "sha256：$(sha256_of "$OUT/initramfs.cpio.gz")"
info "组件与条目清单：$OUT/initfs-info.txt"

if [ "$KEEP_WORK" = "1" ]; then
    info "保留组装目录：$WORK"
else
    rm -rf "$WORK"
fi
