#!/bin/bash
# 启动 ArkOS 移植来的 DraStic（Nintendo DS 独立模拟器，arm64 版，依赖在本机已核对齐全）。
# DraStic 会在运行目录读写配置、存档和即时存档，所以第一次运行时把整个目录拷到 /storage/.config/v168-drastic。
mkdir -p /storage/.config/v168-drastic
if [ ! -f /storage/.config/v168-drastic/.copied ]; then
	cp -a /usr/lib/v168-emulators/drastic/. /storage/.config/v168-drastic/ || exit 1
	touch /storage/.config/v168-drastic/.copied
fi
chmod -R a+rwX /storage/.config/v168-drastic 2>/dev/null
cd /storage/.config/v168-drastic || exit 1
export HOME=/storage
export XDG_CONFIG_HOME=/storage/.config
export XDG_DATA_HOME=/storage/.local/share
exec ./drastic "$1"
