#!/usr/bin/env bash
# V168 · Debian 13 (trixie) arm64 rootfs 构建脚本
#
#   用法: sudo bash rootfs/debian13/build-rootfs.sh <outdir> <modtree/lib/modules>
#   输出: <outdir>/v168-debian13-rootfs.img.gz（ext4，-L v168-rootfs）、rootfs-info.txt、SHA256SUMS
#
# 做的事：
#   1) 解包官方 Debian 13 arm64 云镜像 rootfs（debian-13-generic-arm64.tar.xz，sha512 钉死）
#      —— 2026-12-20 换掉 debootstrap：它 + qemu 模拟 dpkg 要 40+ 分钟，云镜像直接解包几秒
#   2) chroot（qemu-user-static + binfmt）里 apt 装 packages.list 的额外包；清 cloud-init 和
#      Debian 自带内核；生成 ssh host key
#   3) 内核模块（build job 的 v168-modules artifact）装进 /lib/modules/<kver> + depmod
#   4) WMT 固件 → /etc/firmware（内核 WMT 驱动 + wmtctl 都读这里）+ /sbin/wmtctl
#   5) overlay：USB gadget（RNDIS 网络 usb0 10.42.2.2/24 + ACM 串口 ttyGS0 自动登录 root）、
#      v168-wmt.service、NetworkManager 不管 usb0、ShutdownWatchdogSec=60、sshd 配置
#   6) 打 ext4 镜像并 gzip（镜像大小按内容自动算：USED + 25% + 32 MB）
set -euo pipefail

OUT=${1:?用法: build-rootfs.sh <outdir> <modtree/lib/modules>}
MODS=${2:?用法: build-rootfs.sh <outdir> <modtree/lib/modules>}
SUITE=${DEBIAN_SUITE:-trixie}
MIRROR=${DEBIAN_MIRROR:-http://deb.debian.org/debian}
SIZE_MB=${ROOTFS_SIZE_MB:-0}   # 0 = 按内容自动算
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# 包列表单独放 packages.list（CI 的 rootfs 基础 chroot 缓存 key 就是它的 hash）
PKGS_FILE="$HERE/packages.list"
[ -f "$PKGS_FILE" ] || { echo "!!! 找不到 $PKGS_FILE" >&2; exit 1; }
PKGS=$(grep -vE '^[[:space:]]*(#|$)' "$PKGS_FILE" | tr '\n' ' ')
PKGS_INC=$(echo $PKGS | tr ' ' ',')
QEMU_TARBALL_URL=${QEMU_TARBALL_URL:-https://github.com/multiarch/qemu-user-static/releases/download/v7.2.0-1/qemu-aarch64-static.tar.gz}
QEMU_TARBALL_SHA256=${QEMU_TARBALL_SHA256:-b5dd968d522fd5d615d27c77fb1ca0847455d0b8badd7492647e7ab674339247}

log() { echo ">>> $*"; }
die() { echo "!!! $*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "要以 root 跑（chroot/mkfs）"
[ -d "$MODS" ] || die "找不到模块目录：$MODS"
mkdir -p "$OUT"

ROOTFS=$(mktemp -d /var/tmp/v168-rootfs.XXXXXX)
trap 'rm -rf "$ROOTFS"' EXIT
log "rootfs 目录：$ROOTFS"

# 2026-12-20: chroot 里的 apt 是 qemu-user 模拟 arm64 的 dpkg（每包 ~1-3 秒）。
# CI 里把「基础 rootfs」（云镜像解包 + apt 之后、装模块/overlay 之前）缓存起来，
# 下次直接解包（ROOTFS_CACHE=<dir>），命中就跳过整段。
CACHE=${ROOTFS_CACHE:-}
BASE_TAR=""
SKIP_BASE=0
if [ -n "$CACHE" ]; then
  BASE_TAR="$CACHE/v168-rootfs-base.tar"
  if [ -f "$BASE_TAR" ]; then
    log "命中基础 rootfs 缓存：$BASE_TAR（$(stat -c%s "$BASE_TAR") 字节）→ 跳过 云镜像解包 + apt"
    tar -C "$ROOTFS" -xf "$BASE_TAR"
    SKIP_BASE=1
  fi
fi

# 2026-12-21: qemu + binfmt 注册必须在缓存命中时也跑（放在 SKIP_BASE 判断之前）——
# 命中缓存时跳过云镜像解包+apt，但后面 overlay 段还有 chroot（passwd -d root），
# 而 binfmt_misc 注册是 per-runner 的、宿主机 /usr/bin/qemu-aarch64-static 也不在缓存里 →
# 不然 chroot 直接跑 arm64 的 /usr/bin/env 会 'Exec format error'（exit 126，run 50650543129 就挂在这）。
# ---- 2) qemu-user-static + binfmt（chroot 里跑 arm64 的 apt/dpkg 要用）----------------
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

if [ "$SKIP_BASE" = 0 ]; then

# ---- 1) 官方 Debian 13 (trixie) arm64 云镜像 rootfs（替代 debootstrap）----------------
# 2026-12-20: 原来用 debootstrap + qemu 模拟 dpkg 要 40+ 分钟。改成直接解包官方云镜像的
# rootfs（debian-13-generic-arm64.tar.xz，已经装好 systemd/ssh/...），只在 qemu 里 apt 装
# 我们额外要的包（packages.list 里 network-manager / openssh-server 等）。
CLOUD_TAR_URL=${CLOUD_TAR_URL:-https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-arm64.tar.xz}
CLOUD_TAR_SHA512=${CLOUD_TAR_SHA512:-4e95f6b1aef793c79ebb51151c85fe7f2c110a064fed3ebc8a717288d9a56e0a19a792a53475dc2d93ebf1d7c0ba2fc9b19095fd229a04f24babb545eabb2207}
CLOUD_TAR=${CLOUD_TAR:-/var/tmp/v168-cloud-rootfs.tar.xz}
if [ ! -f "$CLOUD_TAR" ]; then
  log "下载官方 Debian 13 arm64 云镜像 rootfs：$CLOUD_TAR_URL"
  curl -fsSL -o "$CLOUD_TAR" "$CLOUD_TAR_URL"
fi
echo "$CLOUD_TAR_SHA512  $CLOUD_TAR" | sha512sum -c - || die "云镜像 rootfs 的 sha512 不对（上游更新了？更新 CLOUD_TAR_SHA512）"
# 注意：云镜像的 tar.xz 里是一个 sparse 的 disk.raw（3 GiB 磁盘镜像，GPT 只有一个分区
# p1 = Linux root (arm64)，ext4）→ 解出来用 losetup -P 挂上，把根文件系统拷进 $ROOTFS。
CLOUD_DISK=${CLOUD_DISK:-/var/tmp/v168-cloud-disk.raw}
log "解包云镜像 disk.raw（$(stat -c%s "$CLOUD_TAR") 字节的 tar.xz）"
rm -f "$CLOUD_DISK"
tar -xJf "$CLOUD_TAR" -C /var/tmp disk.raw
mv -f /var/tmp/disk.raw "$CLOUD_DISK"
ls -lsh "$CLOUD_DISK"
LOOP=$(losetup -Pf --show "$CLOUD_DISK") || die "losetup 失败（$CLOUD_DISK）"
MNT=$(mktemp -d /var/tmp/v168-cloudmnt.XXXXXX)
# 清理做成幂等（|| true）+ 保留原退出码：脚本第 88 行已经手动 umount 过一次，
# 正常结束时 trap 再 umount 会返回 32，而 set -e 在 trap 里同样生效 → 整个脚本退出码变 32
# （2026-12-20 实机：rootfs 全建好了却因这个 exit 32 导致 artifact 上传被 skip）。
cleanup() {
  local rc=$?
  umount "$MNT" 2>/dev/null || true
  rmdir "$MNT" 2>/dev/null || true
  losetup -d "$LOOP" 2>/dev/null || true
  rm -rf "$ROOTFS" 2>/dev/null || true
  exit "$rc"
}
trap cleanup EXIT
log "挂载 ${LOOP}p1 → 拷 rootfs 到 $ROOTFS"
mount -o ro "${LOOP}p1" "$MNT" || die "mount ${LOOP}p1 失败"
cp -a "$MNT/." "$ROOTFS/"
sync
umount "$MNT"; rmdir "$MNT"; losetup -d "$LOOP"
log "云镜像 rootfs 已拷出（$(du -sm "$ROOTFS" | cut -f1) MB）"
# 云镜像的 /etc/fstab 写的是 /dev/vda1 之类，对我们没意义（根分区由 cmdline root= 给）
rm -f "$ROOTFS/etc/fstab"


# 云镜像的 /etc/resolv.conf 通常是指向 systemd-resolved 的符号链接 → chroot 里 DNS 不通，换成普通文件
rm -f "$ROOTFS/etc/resolv.conf"
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > "$ROOTFS/etc/resolv.conf"

log "apt：装 packages.list 里的包 + 清 cloud-init / Debian 自带内核"
chroot "$ROOTFS" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  DEBIAN_FRONTEND=noninteractive PKGS="$PKGS" bash -c '
    set -e
    apt-get update -qq
    apt-get install -y --no-install-recommends $PKGS >/dev/null
    # 云镜像自带、我们不要的东西全清掉（2026-12-20 用户要求「清干净点」）：
    #   cloud-init（每次启动找元数据）、Debian 内核/模块/固件、grub/shim、man、文档、多语言、字体
    apt-get purge -y cloud-init cloud-guest-utils cloud-utils >/dev/null 2>&1 || true
    apt-get purge -y "linux-image-*" "linux-headers-*" "linux-kbuild-*" "firmware-linux*" \
                     "grub-*" "shim-*" "fonts-*" man-db manpages >/dev/null 2>&1 || true
    apt-get autoremove --purge -y >/dev/null 2>&1 || true
    apt-get clean
    rm -rf /var/lib/apt/lists/* /var/cache/apt/* /var/cache/debconf/*.dat-old \
           /etc/cloud /var/lib/cloud /var/log/cloud-init* \
           /boot/* /usr/lib/firmware/* \
           /usr/share/doc/* /usr/share/man/* /usr/share/info/* /usr/share/lintian \
           /usr/share/locale/* \
           /etc/grub.d /boot/grub /usr/share/grub /etc/default/grub \
           /var/log/* /tmp/* /var/tmp/*
    # 机器相关：ssh host key、machine-id 清掉（首次启动重新生成，ssh-keygen -A 现在生成一次）
    rm -f /etc/ssh/ssh_host_*
    rm -f /etc/machine-id; : > /etc/machine-id
    # 云镜像的 debian 用户（uid 1000，带 NOPASSWD sudo）删掉，只留 root（串口自动登录 / ssh 空密码）
    userdel -r debian >/dev/null 2>&1 || true
    ssh-keygen -A >/dev/null 2>&1 || true
    systemctl disable systemd-networkd >/dev/null 2>&1 || true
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
  # 2026-12-20: 直接放 /etc/firmware（内核 WMT 驱动 wmt_conf.h CUST_CFG_WMT_PREFIX = "/etc/firmware/"，
  # 实机报 load /etc/firmware/WMT_SOC.cfg fail；wmtctl 也改成默认 /etc/firmware）。
  mkdir -p "$ROOTFS/etc/firmware"
  cp -a "$WMT_FW/." "$ROOTFS/etc/firmware/"
  chmod -R a+r "$ROOTFS/etc/firmware"
  log "WMT 固件：$(find "$ROOTFS/etc/firmware" -type f | wc -l) 个文件 -> /etc/firmware"
  # 2026-12-22: WIFI NVRAM（原机 nvdata 分区 /APCFG/APRDEB/WIFI，514 B）→ /etc/firmware/nvram/WIFI。
  # 驱动 glLoadNvram() 读这个路径；缺了会让 wlanLoadManufactureData() 的版本检查提前 return
  # → fgEnable5GBand 保持 FALSE → 主 wiphy 丢 5G（iw list 只有 Band 1，nmtui 看不到 5G）。
  if [ -f "$ROOTFS/etc/firmware/nvram/WIFI" ]; then
    log "WIFI NVRAM：/etc/firmware/nvram/WIFI（$(stat -c%s "$ROOTFS/etc/firmware/nvram/WIFI") 字节）"
  else
    log "警告：/etc/firmware/nvram/WIFI 缺失（5G 频段会被内核丢掉，见 docs/0-progress.md 第 79/80 条）"
  fi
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
chmod 0755 "$ROOTFS/usr/local/sbin/v168-usb-up.sh" "$ROOTFS/usr/local/sbin/v168-wmt-up.sh" "$ROOTFS/usr/local/sbin/v168-wifi-up.sh"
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
# 2026-12-22: 屏蔽 systemd-firstboot（Debian 云镜像里 ConditionFirstBoot=yes：/etc/machine-id 为空时
# 会在控制台交互式问 hostname/locale/root 密码 … → 开机停在串口上「需要登录/输入一次」才继续；
# 我们已经在镜像里写了 hostname 和空 root 密码，不需要这个向导）
ln -sfn /dev/null "$ROOTFS/etc/systemd/system/systemd-firstboot.service"
for u in v168-usb.service v168-wmt.service v168-wifi.service; do
  ln -sfn "/etc/systemd/system/$u" "$ROOTFS/etc/systemd/system/multi-user.target.wants/$u"
done
ln -sfn "$GETTY_UNIT_IN" \
        "$ROOTFS/etc/systemd/system/getty.target.wants/serial-getty@ttyGS0.service"

# ---- 4a) apt 源：切 USTC 镜像 + 去掉 Debian 13 云镜像的 mirror+file:/etc/apt/mirrors/*.list 机制 ----
# 2026-12-22 用户要求：apt 输出里不要再出现 `file:/etc/apt/mirrors/debian.list Mirrorlist`，
# 源统一改成 https://mirrors.ustc.edu.cn/debian（+ debian-security）。
# 注意这段在 SKIP_BASE 之后（每次构建都执行；缓存里存的是原镜像的 sources，不动它）。
log "apt 源：切 USTC（mirrors.ustc.edu.cn）"
rm -rf "$ROOTFS/etc/apt/mirrors"
rm -f "$ROOTFS"/etc/apt/sources.list.d/*.sources "$ROOTFS"/etc/apt/sources.list.d/*.list
rm -f "$ROOTFS/etc/apt/sources.list"
mkdir -p "$ROOTFS/etc/apt/sources.list.d"
cat > "$ROOTFS/etc/apt/sources.list.d/debian.sources" <<'SRC'
Types: deb
URIs: https://mirrors.ustc.edu.cn/debian
Suites: trixie trixie-updates
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: https://mirrors.ustc.edu.cn/debian
Suites: trixie-backports
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: https://mirrors.ustc.edu.cn/debian-security
Suites: trixie-security
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
SRC
# machine-id（空文件 → systemd 首次启动生成）
: > "$ROOTFS/etc/machine-id"
# fstab：root 由 initramfs 挂好并 switch_root，这里不写 root 项
cat > "$ROOTFS/etc/fstab" <<'FSTAB'
# V168: root 由 initramfs 挂好并 switch_root 过来，不在 fstab 里重挂
FSTAB
# 串口免密：root 密码置空（agetty --autologin 已经免密，这里再兜底 console 登录）
chroot "$ROOTFS" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin bash -c 'passwd -d root >/dev/null 2>&1 || true'

echo "overlay 清单："
( cd "$ROOTFS" && find etc/systemd/system etc/NetworkManager etc/apt etc/hostname etc/hosts usr/local/sbin sbin/wmtctl etc/firmware -maxdepth 4 2>/dev/null | sort | head -40 )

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
