#!/bin/bash
# V168：在 rootfs 的 chroot 里装宝塔面板（BT-Panel，arm64）
# 由 .github/workflows/rootfs-bt.yml 调用（chroot 内，qemu-user-static 模拟 arm64）。
# 正常 rootfs 构建不带宝塔；这是给群友单独出的「宝塔版」simg 用。
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export DEBIAN_FRONTEND=noninteractive

log() { echo ">>> [bt] $*"; }

log "系统：$(cat /etc/os-release 2>/dev/null | grep -E '^(PRETTY_NAME|VERSION_ID)=' | tr '\n' ' ') 架构：$(uname -m)"

# 1) 宝塔安装脚本依赖的基础工具（rootfs 里可能没装）
log "装基础工具（wget/curl/cron/unzip…）"
apt-get update -qq || true
apt-get install -y --no-install-recommends \
  wget curl ca-certificates unzip tar xz-utils cron procps net-tools \
  >/dev/null 2>&1 || apt-get install -y --no-install-recommends wget curl ca-certificates unzip tar xz-utils cron procps net-tools || true

# 2) 下载并执行宝塔官方安装脚本（arm64 会自己识别架构）
#    官方用法：curl -sSO https://download.bt.cn/install/install_panel.sh && bash install_panel.sh ed8484bec
log "下载宝塔安装脚本"
cd /tmp
if ! curl -fsSL --retry 3 --connect-timeout 20 -o install_panel.sh https://download.bt.cn/install/install_panel.sh; then
  log "警告：download.bt.cn 下载 install_panel.sh 失败"
fi
if [ -s install_panel.sh ]; then
  head -3 install_panel.sh
  log "执行安装脚本（自动回答 y；chroot 里没有 systemd，systemctl start 失败属正常）"
  # 宝塔脚本里 System_Check 用 `ps -ef | grep nginx/php-fpm/mysqld` 判断「已有 Web/mysql 环境」——
  # chroot 里 /proc 挂的是 runner 宿主机的 → 会匹配到宿主机进程 → 要求输入 yes 强制安装（read 的是整行 "yes"）。
  # 所以喂 `yes yes`（不是 `yes`）；不想要这个检查也可以 INSTALL_FORCE=1 但脚本会重置它。
  yes yes | bash install_panel.sh ed8484bec 2>&1 | tail -160
  log "安装脚本退出码：${PIPESTATUS[1]:-?}"
else
  log "错误：install_panel.sh 为空"
fi

# 3) 校验 + 收尾
if [ -d /www/server/panel ]; then
  log "宝塔面板目录：/www/server/panel（$(du -sh /www/server/panel 2>/dev/null | cut -f1)）"
  ls -l /usr/bin/bt /etc/init.d/bt 2>/dev/null || true
  # chroot 里 systemd 没跑：把服务 enable 上（离线可用），开机由 systemd 拉起
  systemctl enable bt 2>/dev/null || true
  ls -l /etc/systemd/system/*bt* /etc/systemd/system/multi-user.target.wants/bt.service 2>/dev/null || true
else
  log "警告：/www/server/panel 不存在 —— 宝塔安装失败"
  ls -l /www 2>/dev/null || true
fi

# 4) 清理安装过程残留（apt 缓存等），免得镜像变大
rm -rf /var/lib/apt/lists/* /var/cache/apt/* /tmp/install_panel.sh /tmp/bt-* /tmp/*.zip 2>/dev/null || true
log "install-bt.sh 结束"
