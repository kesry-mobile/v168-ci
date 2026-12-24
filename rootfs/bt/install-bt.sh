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
  # （PIPESTATUS 只读一次，这里不再重复打）
else
  log "错误：install_panel.sh 为空"
fi

# 3) 校验 + 收尾
if [ -d /www/server/panel ]; then
  log "宝塔面板目录：/www/server/panel（$(du -sh /www/server/panel 2>/dev/null | cut -f1)）"
  ls -l /usr/bin/bt /etc/init.d/bt 2>/dev/null || true

  # 宝塔在 Debian 13 上只装 /etc/init.d/bt（SysV）+ rc 链接，没有 systemd 单元 →
  # 自己写一个 bt.service 并 enable（否则 systemctl enable bt 无效，开机只能靠 sysv-generator 碰运气）
  if [ ! -f /etc/systemd/system/bt.service ]; then
    cat > /etc/systemd/system/bt.service <<'EOS'
[Unit]
Description=BT-Panel (宝塔面板)
After=network.target

[Service]
Type=forking
ExecStart=/etc/init.d/bt start
ExecStop=/etc/init.d/bt stop
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOS
    log "已写 /etc/systemd/system/bt.service"
  fi
  mkdir -p /etc/systemd/system/multi-user.target.wants
  ln -sfn /etc/systemd/system/bt.service /etc/systemd/system/multi-user.target.wants/bt.service
  ls -l /etc/systemd/system/bt.service /etc/systemd/system/multi-user.target.wants/bt.service

  if [ -x /usr/bin/bt ] || [ -x /etc/init.d/bt ]; then
    log "bt 命令：$(ls -l /usr/bin/bt /etc/init.d/bt 2>/dev/null | tr '\n' ' ')"
  else
    log "警告：找不到 bt 命令"
  fi

  # chroot 里不要留后台进程（宝塔安装脚本最后会把面板/Tasks 拉起来）—— 否则后面 umount 会 EBUSY，
  # 镜像带 needs_recovery，删掉的 qemu 二进制也不落盘。
  /etc/init.d/bt stop >/dev/null 2>&1 || true
  pkill -f BT-Panel >/dev/null 2>&1 || true
  pkill -f BT-Tasks >/dev/null 2>&1 || true
  pkill -f 'python.*bt' >/dev/null 2>&1 || true
  sleep 1
  sync
  log "已停掉宝塔后台进程并 sync"
else
  log "错误：/www/server/panel 不存在 —— 宝塔安装失败"
  ls -l /www 2>/dev/null || true
  exit 1
fi

# 4) 清理安装过程残留（apt 缓存等），免得镜像变大
rm -rf /var/lib/apt/lists/* /var/cache/apt/* /tmp/install_panel.sh /tmp/bt-* /tmp/*.zip 2>/dev/null || true
sync
log "install-bt.sh 结束"
