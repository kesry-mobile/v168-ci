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
