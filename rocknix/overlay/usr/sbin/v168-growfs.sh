#!/bin/sh
# V168: 把 /storage 所在的 ext4（= linux 分区，boot=FOLDER=/disk=FOLDER= 都在它上面）在线扩到整个分区。
# resize2fs 对已经扩满的文件系统是空操作，所以重复跑没有副作用；成功后在 /storage 留标记，服务之后不再启动。
# 第一次实机启动这个服务失败了；同一个分区还被只读地挂成 /flash，resize2fs 可能因此拒绝，
# 所以扩容期间先把 /flash 这个挂载点临时改成读写（只影响这一个挂载点），扩完再改回只读。
set -e
SRC=$(awk '$2 == "/storage" { print $1; exit }' /proc/mounts)
# bind 挂载的来源写成 /dev/mmcblk0p24[/rocknix_storage]，去掉方括号部分
DEV=${SRC%%\[*}
if [ -z "${DEV}" ] || [ ! -b "${DEV}" ]; then
	echo "v168-growfs: no block device for /storage ('${SRC}'), skipping" >&2
	exit 0
fi
FLASH_RW=0
if awk '$2 == "/flash" && $4 ~ /(^|,)ro(,|$)/ { found = 1 } END { exit !found }' /proc/mounts; then
	mount -o remount,rw,bind /flash 2>/dev/null && FLASH_RW=1
fi
echo "v168-growfs: resize2fs ${DEV}"
rc=0
/usr/sbin/resize2fs "${DEV}" || rc=$?
[ "${FLASH_RW}" = 1 ] && mount -o remount,ro,bind /flash
[ "${rc}" = 0 ] || { echo "v168-growfs: resize2fs failed (rc=${rc})" >&2; exit "${rc}"; }
touch /storage/.v168-grown
echo "v168-growfs: done: $(df -h /storage | tail -n 1)"
