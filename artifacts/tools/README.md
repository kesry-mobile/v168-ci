# artifacts/tools —— 从 mt6771 的 rescue-boot.img 里抽出来的 aarch64 静态工具

来源：`kesry/mainline-linux-mt6771` release 资产
`https://github.com/kesry/mainline-linux-mt6771/releases/download/source/rescue-boot.img`
（整包 sha256 `9a3e1ded2a3a3969b0f84196eb6a3faff8ccdff951622a63abf7efbcd8f50560`，33,554,432 B）。
它的 ramdisk（gzip cpio）里是静态链接的 aarch64 二进制，直接抄过来用：

| 文件 | 大小 | 来源路径 | 用途 |
| --- | --- | --- | --- |
| `parted` | 1,081,112 | `sbin/parted` | 分区（静态，无 PT_INTERP） |
| `sgdisk` | 1,980,712 | `sbin/sgdisk` | GPT 分区工具（静态） |

CI（`build.yml` → `initfs/build-prod.sh --tools`）会把它们打进 initramfs：
`/sbin/parted`、`/sbin/sgdisk`，外加 `/bin/parted`、`/bin/sgdisk` 软链。

`mke2fs` 不在这里：由 CI 自己编的 busybox 提供（`Alpine 配置 + CONFIG_STATIC=y + CONFIG_MKE2FS=y`，见 `build.yml` 的「编译 busybox」步骤），initramfs 里只有**一个** busybox。
不下载、不联网：文件就在仓库里（`artifacts/tools/`）。

## resize2fs（Alpine e2fsprogs-extra 1.47.2-r2，动态链接）

| 文件 | 大小 | 来源 apk | 说明 |
| --- | --- | --- | --- |
| `resize2fs` | 67,312 | `e2fsprogs-extra-1.47.2-r2.apk`（sha256 `44a4ea56…`）的 `usr/sbin/resize2fs` | 扩 rootfs 镜像用 |
| `libext2fs.so.2.4` | 462,712 | `e2fsprogs-libs-1.47.2-r2.apk`（`43118bb2…`） | 依赖 |
| `libe2p.so.2.3` | 69,136 | 同上 | 依赖 |
| `libcom_err.so.2.1` | 67,320 | `libcom_err-1.47.2-r2.apk`（`f0f5ea8a…`） | 依赖 |
| `ld-musl-aarch64.so.1` | 723,480 | `musl-1.2.5-r13.apk`（`d616c430…`） | 加载器（resize2fs 的 PT_INTERP） |

`initfs/build-prod.sh --tools` 会把它们装成：`/sbin/resize2fs`、`/lib/ld-musl-aarch64.so.1`
（+ `libc.musl-aarch64.so.1` 软链）、`/lib/libext2fs.so.2`、`/lib/libe2p.so.2`、`/lib/libcom_err.so.2`。

---

`artifacts/busyboxconfig` 是 Alpine aports `3.22-stable` 的 `main/busybox/busyboxconfig` 原样副本（1237 行，**BusyBox 1.37.0**，与我们要编的 1.37.0 源码匹配）。
CI 编译自用 busybox 时用它当 `.config`，只改四处：`CONFIG_STATIC=y`、`# CONFIG_PIE`、
`CONFIG_MKE2FS=y`、`CONFIG_MKFS_EXT2=y`（`build.yml` 的「编译 busybox」步骤）。
不放这里在线拉 gitlab.alpinelinux.org 的原因：它对 CI 的 curl 回 418。

## e2fsck（Alpine e2fsprogs 1.47.2-r2）

`e2fsck` 348,144 B（`e2fsprogs-1.47.2-r2.apk`，sha256 `3f57194e…`），和 resize2fs 共用 `/lib` 里那几个
`.so`（libext2fs / libe2p / libcom_err / musl）。`initfs/build-prod.sh --tools` 装成 `/sbin/e2fsck` +
`/sbin/fsck.ext4`（软链）。

用它的地方：`rootfs/initramfs/init` 挂 userdata 时 rw 挂不上（比如分区表改过 / fs 有错）会先跑
`e2fsck -y /dev/mmcblk0p21` 再重试 rw；还不行才退到 ro，并且 trail 写入遇到只读会自动关闭
（不再每 3 s 刷 "can't create ...: Read-only file system"）。
