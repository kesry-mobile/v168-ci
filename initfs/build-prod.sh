#!/usr/bin/env bash
# 构建 V168 生产 initramfs（rootfs/initramfs：/init + /opt/* + busybox）
#
# 与 initfs/build.sh（Alpine rescue initramfs）的区别：这里装的是设备出机时真正用的
# 第一阶段 initramfs（rootfs/initramfs/README.md）——`init` 负责挂 userdata、loop 挂
# rootfs 镜像、供给后 switch_root 到 Debian systemd。这里只做「下载 + 组装 + 打包」，
# 不编译任何代码，也不需要交叉工具链。
#
# 组件：Alpine busybox-static（版本 + sha256 与 initfs/build.sh 同一份，静态、不依赖 libc）
#       + rootfs/initramfs/{init,opt/*}
#
# 用法：initfs/build-prod.sh [--out DIR] [--work DIR] [--cache DIR] [--mirror URL] [--modules DIR] [--kver VER]
#   --modules DIR  把该目录下的 *.ko 放进 initramfs 的 /lib/modules/<kver>/（见 --kver）
#   --kver VER     模块目录名，默认 7.0.10（7.3.9 的包传 7.3.9；init 脚本按 /lib/modules/*/ 找，不认版本）
#   --tools DIR    把 parted / sgdisk / resize2fs（+ musl 与 e2fsprogs 的 .so）放进 /sbin、/lib
#   --busybox BIN  用自己编的 busybox（Alpine 配置 + 静态）代替下载 Alpine busybox-static
#   --e2fs-tools DIR  里面的 mkfs.ext4（静态 mke2fs，CI 现编）→ /sbin/mkfs.ext4（+ mkfs.ext2/3 软链）
#                  （默认 $REPO/artifacts/tools，来自 mt6771 的 rescue-boot.img，见其 README）
# 产物：<out>/initramfs.cpio.gz、<out>/initfs-prod-info.txt
set -euo pipefail
umask 022

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
OUT=$REPO/out
MODS=""
KVER=7.0.10
BUSYBOX_BIN=""
E2FS_TOOLS=""
# 工具（parted/sgdisk）默认就用仓库里的 artifacts/tools（不联网）
TOOLS=$REPO/artifacts/tools
WORK=${TMPDIR:-/tmp}/v168-initfs-prod
CACHE=${V168_INITFS_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/v168-initfs}
MIRROR=${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine/v3.22/main/aarch64}
PROD=$REPO/rootfs/initramfs

die()  { printf 'build-prod.sh: 错误：%s\n' "$*" >&2; exit 1; }
info() { printf '[initfs-prod] %s\n' "$*"; }

while [ $# -gt 0 ]; do
    case $1 in
        --out)   OUT=$2; shift 2 ;;
        --work)  WORK=$2; shift 2 ;;
        --cache) CACHE=$2; shift 2 ;;
        --mirror) MIRROR=$2; shift 2 ;;
        --modules) MODS=$2; shift 2 ;;
        --kver) KVER=$2; shift 2 ;;
        --tools) TOOLS=$2; shift 2 ;;
        --busybox) BUSYBOX_BIN=$2; shift 2 ;;
        --e2fs-tools) E2FS_TOOLS=$2; shift 2 ;;
        -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "未知参数：$1" ;;
    esac
done

PKG_BUSYBOX=busybox-static-1.37.0-r21
SHA_BUSYBOX=0abd6363fa000084690b08e3df5500c3ea890a641d6807666c06ad2b0fa60541

# 生产 init 用到的 applet（grep 出来的）加上常用的一整套
APPLETS="sh ash ls cat cp mv rm mkdir rmdir ln echo printf sleep sync mount umount \
df du ps kill killall dmesg free uname uptime date id ifconfig ip udhcpc route ping \
vi sed awk grep find xargs head tail wc sort cut tr tar gzip gunzip zcat dd mdev \
blkid fdisk sfdisk lsblk insmod rmmod modprobe lsmod switch_root setsid getty clear \
hexdump od stat touch chmod chown mknod mountpoint pivot_root more less wget nc \
reboot poweroff halt losetup tee seq basename dirname readlink realpath env printenv \
test true false yes which timeout watch sha256sum md5sum du mke2fs mkfs.ext2 mkfs.vfat"

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1
    else die "找不到 sha256sum / shasum"; fi
}

fetch_apk() { # $1=pkg $2=sha256
    local pkg=$1 want=$2 apk=$CACHE/$1.apk url=$MIRROR/$1.apk attempt
    mkdir -p "$CACHE"
    if [ -s "$apk" ] && [ "$(sha256_of "$apk")" = "$want" ]; then
        info "缓存命中：$pkg"; return 0
    fi
    rm -f "$apk"
    for attempt in 1 2 3; do
        info "下载 $url（第 $attempt 次）"
        if curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$apk.part" "$url"; then
            mv "$apk.part" "$apk"; break
        fi
        rm -f "$apk.part"; sleep 3
    done
    [ -s "$apk" ] || die "下载失败：$url"
    local got; got=$(sha256_of "$apk")
    [ "$got" = "$want" ] || die "sha256 校验失败：$pkg 期望 $want 实际 $got"
}

[ -f "$PROD/init" ] || die "缺少 $PROD/init（rootfs/initramfs）"

rm -rf "$WORK"; EX=$WORK/extract; ROOT=$WORK/rootfs
mkdir -p "$EX" "$ROOT" "$OUT"

if [ -n "$BUSYBOX_BIN" ]; then
    [ -f "$BUSYBOX_BIN" ] || die "找不到 --busybox 指定的文件：$BUSYBOX_BIN"
    info "busybox：用自编的 $BUSYBOX_BIN（$(stat -c%s "$BUSYBOX_BIN") 字节，Alpine 配置 + 静态 + mke2fs）"
else
    fetch_apk "$PKG_BUSYBOX" "$SHA_BUSYBOX"
    mkdir -p "$EX/busybox"
    tar -xzf "$CACHE/$PKG_BUSYBOX.apk" -C "$EX/busybox" 2>/dev/null || die "解包 busybox 失败"
    [ -f "$EX/busybox/bin/busybox.static" ] || die "busybox apk 里没有 bin/busybox.static"
    BUSYBOX_BIN="$EX/busybox/bin/busybox.static"
    info "busybox：Alpine busybox-static apk（$PKG_BUSYBOX）"
fi

info "组装生产 initramfs：$ROOT"
mkdir -p "$ROOT"/{bin,sbin,lib,usr/bin,usr/sbin,usr/lib,etc,proc,sys,dev,tmp,run,mnt,root,dev/pts,opt}
cp "$BUSYBOX_BIN" "$ROOT/bin/busybox"
chmod 0755 "$ROOT/bin/busybox"
for a in $APPLETS; do ln -sfn busybox "$ROOT/bin/$a"; done

cp "$PROD/init" "$ROOT/init"
chmod 0755 "$ROOT/init"
if [ -d "$PROD/opt" ]; then
    cp -a "$PROD/opt/." "$ROOT/opt/"
    find "$ROOT/opt" -name '*.sh' -exec chmod 0755 {} +
    find "$ROOT/opt" -type f ! -name '*.sh' -exec chmod 0644 {} +
    chmod 0755 "$ROOT/opt" 2>/dev/null || true
fi

if [ -n "$TOOLS" ] && [ -d "$TOOLS" ]; then
    mkdir -p "$ROOT/sbin" "$ROOT/bin"
    for t in parted sgdisk; do
        if [ -f "$TOOLS/$t" ]; then
            cp "$TOOLS/$t" "$ROOT/sbin/$t"; chmod 0755 "$ROOT/sbin/$t"
            ln -sfn "../sbin/$t" "$ROOT/bin/$t"
        fi
    done
    # mkfs.ext4：CI 现编的静态 e2fsprogs mke2fs（busybox 只有 ext2 的 mkfs.ext2，没有 ext4）
    if [ -n "$E2FS_TOOLS" ] && [ -f "$E2FS_TOOLS/mkfs.ext4" ]; then
        cp "$E2FS_TOOLS/mkfs.ext4" "$ROOT/sbin/mkfs.ext4"; chmod 0755 "$ROOT/sbin/mkfs.ext4"
        ln -sfn mkfs.ext4 "$ROOT/sbin/mkfs.ext2"
        ln -sfn mkfs.ext4 "$ROOT/sbin/mkfs.ext3"
        info "mkfs.ext4：$E2FS_TOOLS/mkfs.ext4（$(stat -c%s "$E2FS_TOOLS/mkfs.ext4") 字节，静态）"
    fi
    # e2fsck：Alpine e2fsprogs 的动态二进制（和 resize2fs 共用 /lib 里那几个 .so）
    # 2026-12-20: 分区表改过之后 userdata 可能只能 ro 挂，init 见到 /sbin/e2fsck 会先 e2fsck -y 再重试 rw
    if [ -f "$TOOLS/e2fsck" ]; then
        cp "$TOOLS/e2fsck" "$ROOT/sbin/e2fsck"; chmod 0755 "$ROOT/sbin/e2fsck"
        ln -sfn e2fsck "$ROOT/sbin/fsck.ext4"
    fi
    # resize2fs：Alpine e2fsprogs-extra 的动态二进制，配 musl 加载器 + libext2fs/libe2p/libcom_err
    if [ -f "$TOOLS/resize2fs" ]; then
        cp "$TOOLS/resize2fs" "$ROOT/sbin/resize2fs"; chmod 0755 "$ROOT/sbin/resize2fs"
        mkdir -p "$ROOT/lib"
        for f in ld-musl-aarch64.so.1 libext2fs.so.2.4 libe2p.so.2.3 libcom_err.so.2.1; do
            if [ -f "$TOOLS/$f" ]; then cp "$TOOLS/$f" "$ROOT/lib/$f"; chmod 0755 "$ROOT/lib/$f"; fi
        done
        ln -sfn ld-musl-aarch64.so.1 "$ROOT/lib/libc.musl-aarch64.so.1"
        ln -sfn libext2fs.so.2.4 "$ROOT/lib/libext2fs.so.2"
        ln -sfn libe2p.so.2.3 "$ROOT/lib/libe2p.so.2"
        ln -sfn libcom_err.so.2.1 "$ROOT/lib/libcom_err.so.2"
    fi
    info "工具：$(ls "$ROOT/sbin" | tr '\n' ' ')"
fi

if [ -n "$MODS" ] && [ -d "$MODS" ]; then
    mkdir -p "$ROOT/lib/modules/$KVER"
    cp "$MODS"/*.ko "$ROOT/lib/modules/$KVER/" 2>/dev/null || true
    info "模块：$(ls "$ROOT/lib/modules/$KVER" | wc -l) 个 .ko（$(du -sh "$ROOT/lib/modules/$KVER" | cut -f1)）-> /lib/modules/$KVER"
fi

# WMT/WiFi/BT/GNSS 固件 → /etc/firmware（内核 WMT 驱动 wmt_conf.h CUST_CFG_WMT_PREFIX）
WMT_SRC=$REPO/artifacts/wmt
if [ -d "$WMT_SRC/firmware" ]; then
    # 2026-12-20: 直接放 /etc/firmware（内核 WMT 驱动 wmt_conf.h CUST_CFG_WMT_PREFIX = "/etc/firmware/"）
    mkdir -p "$ROOT/etc/firmware"
    cp -a "$WMT_SRC/firmware/." "$ROOT/etc/firmware/"
    chmod -R a+r "$ROOT/etc/firmware"
    info "WMT 固件：$(find "$ROOT/etc/firmware" -type f | wc -l) 个文件 -> /etc/firmware"
fi

# WMT 用户态 wmtctl（Go 静态二进制，CI 的 Go 构建步骤给出；没给就跳过）
if [ -n "${WMTCTL_BIN:-}" ] && [ -f "${WMTCTL_BIN}" ]; then
    mkdir -p "$ROOT/sbin"
    cp "${WMTCTL_BIN}" "$ROOT/sbin/wmtctl"
    chmod 0755 "$ROOT/sbin/wmtctl"
    info "WMT 用户态：/sbin/wmtctl（$(stat -c%s "$ROOT/sbin/wmtctl") 字节）"
fi

info "打包 cpio newc + gzip -9 -n"
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-0}
python3 "$HERE/mkcpio.py" "$ROOT" > "$OUT/initramfs.cpio"
gzip -9 -n -c "$OUT/initramfs.cpio" > "$OUT/initramfs.cpio.gz"
rm -f "$OUT/initramfs.cpio"
[ -s "$OUT/initramfs.cpio.gz" ] || die "initramfs.cpio.gz 生成失败"

{
    echo "# V168 生产 initramfs 构建信息"
    echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "busybox=$PKG_BUSYBOX sha256=$SHA_BUSYBOX"
    echo "init=$PROD/init sha256=$(sha256_of "$PROD/init")"
    echo "opt_files=$(find "$PROD/opt" -type f 2>/dev/null | wc -l)"
    echo "applets=$(echo $APPLETS | wc -w)"
    echo "modules_dir=/lib/modules/$KVER"
    echo "modules=$(ls "$ROOT/lib/modules/$KVER" 2>/dev/null | tr '\n' ' ')"
    echo "wmt_firmware=$(find "$ROOT/etc/firmware" -type f 2>/dev/null | wc -l)"
    echo "wmtctl=$([ -x "$ROOT/sbin/wmtctl" ] && echo yes || echo no)"
    echo "tools=$(ls "$ROOT/sbin" 2>/dev/null | tr '\n' ' ') libs=$(ls "$ROOT/lib" 2>/dev/null | tr '\n' ' ') mke2fs_applet=$(grep -c -a '^mke2fs$' "$ROOT/bin/busybox" 2>/dev/null || echo '?')"
    echo "initramfs.cpio.gz size=$(stat -c%s "$OUT/initramfs.cpio.gz") sha256=$(sha256_of "$OUT/initramfs.cpio.gz")"
} > "$OUT/initfs-prod-info.txt"
cat "$OUT/initfs-prod-info.txt"
