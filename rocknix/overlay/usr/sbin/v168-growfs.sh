#!/bin/sh
# V168: 把 /storage 所在的 ext4（= linux 分区，boot=FOLDER=/disk=FOLDER= 都在它上面）在线扩到整个分区。
# resize2fs 对已经扩满的文件系统是空操作，所以重复跑没有副作用；成功后在 /storage 留标记，
# 服务之后不再启动。
set -e
SRC=$(awk '$2 == "/storage" { print $1; exit }' /proc/mounts)
# bind 挂载的来源写成 /dev/mmcblk0p24[/rocknix_storage]，去掉方括号部分
DEV=${SRC%%\[*}
if [ -z "${DEV}" ] || [ ! -b "${DEV}" ]; then
	echo "v168-growfs: 找不到 /storage 的块设备（/proc/mounts 里是 '${SRC}'），跳过" >&2
	exit 0
fi
echo "v168-growfs: resize2fs ${DEV}"
/usr/sbin/resize2fs "${DEV}"
touch /storage/.v168-grown
