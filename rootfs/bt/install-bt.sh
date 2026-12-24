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
  # 宝塔脚本有两个交互提问（都要喂对，不然要么死循环要么取消）：
  #   1) `while [ "$go" != 'y' ] && [ "$go" != 'n' ]; do read ... (y/n)` → 必须给字面量 `y`（给 `yes` 会死循环）
  #   2) System_Check 用 `ps -ef | grep nginx/php-fpm/mysqld` 判断「已有 Web/mysql 环境」—— chroot 里 /proc
  #      挂的是 runner 宿主机的 → 假阳性 → Install_Check 要求 `read -p "输入yes强制安装: "` 给字面量 `yes`
  # 所以喂 `y` + `yes` 两行。顺带 export INSTALL_FORCE=true 让 Install_Check 直接跳过（双保险）。
  export INSTALL_FORCE=true
  printf 'y\nyes\n' | bash install_panel.sh ed8484bec 2>&1 | tail -200
  rc=${PIPESTATUS[1]:-0}
  log "安装脚本退出码：$rc"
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
  # 万一 bt.service 没 enable 上（chroot 里 systemctl enable 偶尔失败），手工补软链
  if [ -f /etc/systemd/system/bt.service ] || [ -f /usr/lib/systemd/system/bt.service ]; then
    UNIT=$( [ -f /etc/systemd/system/bt.service ] && echo /etc/systemd/system/bt.service || echo /usr/lib/systemd/system/bt.service )
    ln -sfn "$UNIT" /etc/systemd/system/multi-user.target.wants/bt.service 2>/dev/null || true
    log "bt.service 已在：$UNIT"
  else
    log "警告：找不到 bt.service（面板装了但没有 systemd 单元）"
  fi
  if [ -x /usr/bin/bt ] || [ -x /etc/init.d/bt ]; then
    log "bt 命令：$(ls -l /usr/bin/bt /etc/init.d/bt 2>/dev/null | tr '\n' ' ')"
  else
    log "警告：找不到 bt 命令"
  fi
else
  log "错误：/www/server/panel 不存在 —— 宝塔安装失败"
  ls -l /www 2>/dev/null || true
  exit 1
fi

# 4) 清理安装过程残留（apt 缓存等），免得镜像变大
rm -rf /var/lib/apt/lists/* /var/cache/apt/* /tmp/install_panel.sh /tmp/bt-* /tmp/*.zip 2>/dev/null || true
log "install-bt.sh 结束"
