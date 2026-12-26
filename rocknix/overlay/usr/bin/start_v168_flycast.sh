#!/bin/bash
# 启动 ArkOS 移植来的 Flycast（Dreamcast 独立模拟器，arm64 版，依赖在本机已核对齐全）。
# 由 runemu.sh 调用：start_v168_flycast.sh <ROM路径> <平台名>
mkdir -p /storage/.config/flycast
export HOME=/storage
export XDG_CONFIG_HOME=/storage/.config
export XDG_DATA_HOME=/storage/.local/share
cd /usr/lib/v168-emulators/flycast || exit 1
exec ./flycast "$1"
