#!/usr/bin/env bash
# V168 · Debian 13 (trixie) arm64 rootfs 构建脚本
#
#   用法: sudo bash rootfs/debian13/build-rootfs.sh <outdir> <modtree/lib/modules>
#   输出: <outdir>/v168-debian13-rootfs.img.gz（ext4，-L v168-rootfs）、rootfs-info.txt、SHA256SUMS
#
# 做的事：
#   1) debootstrap --arch=arm64 --foreign trixie（用 Debian 自己的 debootstrap —— Ubuntu 24.04
#      自带的那份不认识 trixie）
#   2) 第二段（qemu-user-static + chroot）装 systemd 等
#   3) 内核模块（make modules_install 的输出）装进 /lib/modules/<kver> + depmod
#   4) USB 串口：configfs acm.gs0 gadget（v168-usbserial.service）+
#      serial-getty@ttyGS0 自动登录 root（免密码）
#   5) 打 ext4 镜像并 gzip
set -euo pipefail

OUT=${1:?用法: build-rootfs.sh <outdir> <modtree/lib/modules>}
MODS=${2:?用法: build-rootfs.sh <outdir> <modtree/lib/modules>}
SUITE=${DEBIAN_SUITE:-trixie}
MIRROR=${DEBIAN_MIRROR:-http://deb.debian.org/debian}
SIZE_MB=${ROOTFS_SIZE_MB:-0}   # 0 = 按内容自动算
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
DEBOOTSTRAP_DEB=${DEBOOTSTRAP_DEB:-http://deb.debian.org/debian/pool/main/d/debootstrap/debootstrap_1.0.145_all.deb}
DEBOOTSTRAP_SHA256=${DEBOOTSTRAP_SHA256:-2f044d9eac26e91bdee55e2d5907216c62c094ef21a88b4482cfa154b3c70c03}
QEMU_TARBALL_URL=${QEMU_TARBALL_URL:-https://github.com/multiarch/qemu-user-static/releases/download/v7.2.0-1/qemu-aarch64-static.tar.gz}
QEMU_TARBALL_SHA256=${QEMU_TARBALL_SHA256:-b5dd968d522fd5d615d27c77fb1ca0847455d0b8badd7492647e7ab674339247}

log() { echo ">>> $*"; }
die() { echo "!!! $*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "要以 root 跑（debootstrap/chroot/mkfs）"
[ -d "$MODS" ] || die "找不到模块目录：$MODS"
mkdir -p "$OUT"

ROOTFS=$(mktemp -d /var/tmp/v168-rootfs.XXXXXX)
trap 'rm -rf "$ROOTFS"' EXIT
log "rootfs 目录：$ROOTFS"

# 2026-12-20: debootstrap 第二段 + apt 都是 qemu-user 模拟 arm64 的 dpkg（每包 ~1-3 秒），
# 要 25-35 分钟。CI 里把「基础 rootfs」（debootstrap + apt 之后、装模块/overlay 之前）缓存起来，
# 下次直接解包（ROOTFS_CACHE=<dir>），命中就跳过整段。
CACHE=${ROOTFS_CACHE:-}
BASE_TAR=""
SKIP_BASE=0
if [ -n "$CACHE" ]; then
  BASE_TAR="$CACHE/v168-rootfs-base.tar"
  if [ -f "$BASE_TAR" ]; then
    log "命中基础 rootfs 缓存：$BASE_TAR（$(stat -c%s "$BASE_TAR") 字节）→ 跳过 debootstrap + apt"
    tar -C "$ROOTFS" -xf "$BASE_TAR"
    SKIP_BASE=1
  fi
fi

if [ "$SKIP_BASE" = 0 ]; then

# ---- 1) debootstrap（Debian 1.0.145 才有 trixie 脚本）-------------------------------
if [ ! -f /usr/share/debootstrap/scripts/$SUITE ]; then
  log "装 Debian 的 debootstrap（$DEBOOTSTRAP_DEB）"
  curl -fsSL -o /tmp/debootstrap.deb "$DEBOOTSTRAP_DEB"
  echo "$DEBOOTSTRAP_SHA256  /tmp/debootstrap.deb" | sha256sum -c -
  dpkg-deb -x /tmp/debootstrap.deb /tmp/dbs
  apt-get install -y --no-install-recommends debootstrap >/dev/null
  cp -a /tmp/dbs/usr/share/debootstrap/. /usr/share/debootstrap/
  cp -f /tmp/dbs/usr/sbin/debootstrap /usr/sbin/debootstrap
fi
[ -f /usr/share/debootstrap/scripts/$SUITE ] || die "debootstrap 仍然没有 $SUITE 脚本"

log "debootstrap --arch=arm64 --foreign $SUITE（minbase + systemd）"
debootstrap --arch=arm64 --foreign --variant=minbase \
  --include=systemd,systemd-sysv,udev,kmod,util-linux,procps,ca-certificates,iproute2,iputils-ping,less,nano,e2fsprogs \
  "$SUITE" "$ROOTFS" "$MIRROR"

# ---- 2) 第二段（qemu-user-static）--------------------------------------------------
# Ubuntu 26.04 (resolute) 上 `qemu-user-static` 成了虚拟包（apt 装不了：no installation
# candidate）→ 没有 /usr/bin/qemu-aarch64-static 就下 multiarch/qemu-user-static 的静态
# qemu-aarch64-static（v7.2.0-1，sha256 钉死）
if [ ! -x /usr/bin/qemu-aarch64-static ]; then
  log "下载静态 qemu-aarch64-static（multiarch v7.2.0-1）"
  curl -fsSL -o /tmp/qemu-aarch64-static.tar.gz "$QEMU_TARBALL_URL"
  echo "$QEMU_TARBALL_SHA256  /tmp/qemu-aarch64-static.tar.gz" | sha256sum -c -
  tar xzf /tmp/qemu-aarch64-static.tar.gz -C /tmp qemu-aarch64-static
  install -m 0755 /tmp/qemu-aarch64-static /usr/bin/qemu-aarch64-static
fi
cp -a /usr/bin/qemu-aarch64-static "$ROOTFS/usr/bin/"
if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
  log "注册 binfmt_misc qemu-aarch64"
  update-binfmts --install qemu-aarch64 /usr/bin/qemu-aarch64-static \
    --magic '\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00' \
    --mask '\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff' \
    2>&1 | tail -2 || true
fi
update-binfmts --enable qemu-aarch64 2>/dev/null || true
ls -l /proc/sys/fs/binfmt_misc/qemu-aarch64 2>/dev/null || die "binfmt_misc qemu-aarch64 没注册上（/proc/sys/fs/binfmt_misc 挂了吗？）"
log "debootstrap 第二段（chroot + qemu）"
chroot "$ROOTFS" /debootstrap/debootstrap --second-stage

log "apt 收尾（locale 不装，只确认 systemd/agetty/kmod 在）"
chroot "$ROOTFS" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  DEBIAN_FRONTEND=noninteractive bash -c '
    set -e
    apt-get update -qq
    apt-get install -y --no-install-recommends dbus systemd-timesyncd \
      network-manager wpasupplicant wireless-tools iw rfkill net-tools \
      curl wget htop tree unzip zip file strace tcpdump usbutils psmisc vim-tiny \
      openssh-server >/dev/null
    apt-get clean
    rm -rf /var/lib/apt/lists/*
  '

if [ -n "$BASE_TAR" ]; then
  mkdir -p "$CACHE"
  tar -C "$ROOTFS" -cf "$BASE_TAR" .
  log "已写基础 rootfs 缓存：$BASE_TAR（$(stat -c%s "$BASE_TAR") 字节）"
fi

fi   # SKIP_BASE

# ---- 3) 内核模块 ------------------------------------------------------------------
KVER=$(ls "$MODS" | head -1)
[ -n "$KVER" ] || die "$MODS 里没有内核版本目录"
log "内核模块：$MODS/$KVER -> /lib/modules/$KVER"
mkdir -p "$ROOTFS/lib/modules/$KVER"
cp -a "$MODS/$KVER/." "$ROOTFS/lib/modules/$KVER/"
depmod -b "$ROOTFS" "$KVER"
echo "模块数：$(find "$ROOTFS/lib/modules/$KVER" -name '*.ko*' | wc -l)（含 modules.dep/alises）"

# ---- 3b) WMT 固件 + wmtctl（WiFi/BT/GNSS 用户态）------------------------------------
WMT_FW=${WMT_FIRMWARE_DIR:-$HERE/../../artifacts/wmt/firmware}
if [ -d "$WMT_FW" ]; then
  mkdir -p "$ROOTFS/vendor/firmware"
  cp -a "$WMT_FW/." "$ROOTFS/vendor/firmware/"
  chmod -R a+r "$ROOTFS/vendor/firmware"
  log "WMT 固件：$(find "$ROOTFS/vendor/firmware" -type f | wc -l) 个文件 -> /vendor/firmware"
  # 内核 WMT 驱动读 /etc/firmware/WMT_SOC.cfg（wmt_conf.h CUST_CFG_WMT_PREFIX），wmtctl 默认读
  # /vendor/firmware → 给 /etc/firmware 做个软链（实机 2026-12-20 报 load /etc/firmware/WMT_SOC.cfg fail）
  mkdir -p "$ROOTFS/etc"
  ln -sfn /vendor/firmware "$ROOTFS/etc/firmware"
  log "WMT 固件路径：/etc/firmware -> /vendor/firmware"
else
  log "警告：找不到 WMT 固件目录 $WMT_FW（WiFi 会起不来）"
fi
if [ -n "${WMTCTL_BIN:-}" ] && [ -f "$WMTCTL_BIN" ]; then
  install -m 0755 "$WMTCTL_BIN" "$ROOTFS/sbin/wmtctl"
  log "wmtctl：$WMTCTL_BIN（$(stat -c%s "$WMTCTL_BIN") 字节）-> /sbin/wmtctl"
else
  log "警告：没给 WMTCTL_BIN（wmtctl 不装，WiFi 用户态缺失）"
fi

# ---- 4) overlay（usb 串口 gadget + 自动登录 + hostname）----------------------------
log "覆盖层：$HERE/overlay"
cp -a "$HERE/overlay/." "$ROOTFS/"
chmod 0755 "$ROOTFS/usr/local/sbin/v168-usb-up.sh" "$ROOTFS/usr/local/sbin/v168-wmt-up.sh"
# agetty 的登录程序 /etc/securetty 加上 ttyGS0
if [ -f "$ROOTFS/etc/securetty" ]; then
  grep -qx 'ttyGS0' "$ROOTFS/etc/securetty" || echo 'ttyGS0' >> "$ROOTFS/etc/securetty"
else
  echo 'ttyGS0' > "$ROOTFS/etc/securetty"
fi
# 自动登录 drop-in 用的 getty 单元来自 systemd 包
GETTY_UNIT=$(ls "$ROOTFS"/usr/lib/systemd/system/serial-getty@.service 2>/dev/null || \
             ls "$ROOTFS"/lib/systemd/system/serial-getty@.service 2>/dev/null || true)
[ -n "$GETTY_UNIT" ] || die "rootfs 里没有 serial-getty@.service"
GETTY_UNIT_IN=${GETTY_UNIT#"$ROOTFS"}   # rootfs 里看到的路径（/usr/lib/... 或 /lib/...）
mkdir -p "$ROOTFS/etc/systemd/system/multi-user.target.wants" \
         "$ROOTFS/etc/systemd/system/getty.target.wants"
for u in v168-usb.service v168-wmt.service; do
  ln -sfn "/etc/systemd/system/$u" "$ROOTFS/etc/systemd/system/multi-user.target.wants/$u"
done
ln -sfn "$GETTY_UNIT_IN" \
        "$ROOTFS/etc/systemd/system/getty.target.wants/serial-getty@ttyGS0.service"
# machine-id（空文件 → systemd 首次启动生成）
: > "$ROOTFS/etc/machine-id"
# fstab：root 由 initramfs 挂好并 switch_root，这里不写 root 项
cat > "$ROOTFS/etc/fstab" <<'FSTAB'
# V168: root 由 initramfs 挂好并 switch_root 过来，不在 fstab 里重挂
FSTAB
# 串口免密：root 密码置空（agetty --autologin 已经免密，这里再兜底 console 登录）
chroot "$ROOTFS" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin bash -c 'passwd -d root >/dev/null 2>&1 || true'

echo "overlay 清单："
( cd "$ROOTFS" && find etc/systemd/system etc/NetworkManager etc/hostname etc/hosts usr/local/sbin sbin/wmtctl vendor/firmware -maxdepth 4 2>/dev/null | sort | head -40 )

# ---- 5) 打 ext4 镜像 ---------------------------------------------------------------
IMG="$OUT/v168-debian13-rootfs.img"
USED_MB=$(du -sm "$ROOTFS" | cut -f1)
# 2026-12-20: 镜像大小按实际内容算（不要固定 1536 MB）—— USED + 25% + 32 MB 余量；
# 要固定大小就设 ROOTFS_SIZE_MB=<MB>。
AUTO_SIZE=0
if [ "${SIZE_MB:-0}" -le 0 ] 2>/dev/null; then
  SIZE_MB=$(( USED_MB + USED_MB / 4 + 32 )); AUTO_SIZE=1
fi
log "rootfs 内容 ${USED_MB} MB → 镜像 ${SIZE_MB} MB（auto=$AUTO_SIZE）"
rm -f "$IMG"
truncate -s "${SIZE_MB}M" "$IMG"
mkfs.ext4 -q -F -L v168-rootfs -d "$ROOTFS" "$IMG"
# Android sparse 镜像（simg）：fastboot flash 线刷用（少传全零块）
python3 "$HERE/../../tools/raw2simg.py" "$IMG" "$OUT/v168-debian13-rootfs.simg"
gzip -f -1 "$IMG"
ls -l "$OUT/v168-debian13-rootfs.img.gz" "$OUT/v168-debian13-rootfs.simg"

# ---- 6) 信息 ----------------------------------------------------------------------
{
  echo "# V168 Debian 13 rootfs 构建信息"
  echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "suite=$SUITE"
  echo "arch=arm64"
  echo "kernel_version_for_modules=$KVER"
  echo "modules=$(find "$ROOTFS/lib/modules/$KVER" -name '*.ko*' | wc -l)"
  echo "rootfs_used_mb=$USED_MB"
  echo "image_size_mb=$SIZE_MB"
  echo "image_label=v168-rootfs"
  echo "usb_gadget=configfs rndis.usb0 (usb0 10.42.2.2/24, 无网关) + acm.gs0 (/dev/ttyGS0) (v168-usb.service)"
  echo "login=serial-getty@ttyGS0 agetty --autologin root（免密码）"
  echo "root_password=空（passwd -d root）"
  echo "image=v168-debian13-rootfs.img.gz size=$(stat -c%s "$OUT/v168-debian13-rootfs.img.gz") sha256=$(sha256sum "$OUT/v168-debian13-rootfs.img.gz" | cut -d' ' -f1)"
  echo "simg=v168-debian13-rootfs.simg size=$(stat -c%s "$OUT/v168-debian13-rootfs.simg") sha256=$(sha256sum "$OUT/v168-debian13-rootfs.simg" | cut -d' ' -f1)"
  echo
  echo "# 用法"
  echo "1) 设备上有一个 GPT partlabel 为 'linux' 的分区（/sys/class/block/*/uevent 的 PARTNAME=linux）"
  echo "2a) fastboot 线刷（用 sparse 镜像，不用解压）： fastboot flash linux v168-debian13-rootfs.simg"
  echo "2b) 或从 Android/Linux 侧 dd： gunzip -c v168-debian13-rootfs.img.gz | dd of=/dev/block/by-name/linux bs=4M"
  echo "3) fastboot boot boot-linux-v168.img（无 initramfs，cmdline root=PARTLABEL=linux rootfstype=ext4 rootwait rw）"
  echo "4) USB 插上主机 → /dev/ttyACM* 或 COM 口 → 直接 root shell（systemd 起来前串口上还能看到内核日志）"
} > "$OUT/rootfs-info.txt"
cat "$OUT/rootfs-info.txt"
( cd "$OUT" && : > SHA256SUMS && for f in v168-debian13-rootfs.img.gz v168-debian13-rootfs.simg rootfs-info.txt; do [ -f "$f" ] && sha256sum "$f" >> SHA256SUMS; done )
