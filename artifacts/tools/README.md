# artifacts/tools —— 从 mt6771 的 rescue-boot.img 里抽出来的 aarch64 静态工具

来源：`kesry/mainline-linux-mt6771` release 资产
`https://github.com/kesry/mainline-linux-mt6771/releases/download/source/rescue-boot.img`
（整包 sha256 `9a3e1ded2a3a3969b0f84196eb6a3faff8ccdff951622a63abf7efbcd8f50560`，33,554,432 B）。
它的 ramdisk（gzip cpio）里是静态链接的 aarch64 二进制，直接抄过来用：

| 文件 | 大小 | 来源路径 | 用途 |
| --- | --- | --- | --- |
| `parted` | 1,081,112 | `sbin/parted` | 分区（静态，无 PT_INTERP） |
| `sgdisk` | 1,980,712 | `sbin/sgdisk` | GPT 分区工具（静态） |
| `busybox-mt6771` | 1,914,704 | `bin/busybox`（BusyBox v1.36.1） | 提供 **mke2fs** applet（Alpine 的 busybox-static 没有 mkfs.ext*） |

CI（`build.yml` → `initfs/build-prod.sh --tools`）会把它们打进 initramfs：
`/sbin/parted`、`/sbin/sgdisk`、`/bin/busybox-mt6771` + `/bin/mke2fs`（软链）、`/bin/parted`、`/bin/sgdisk`。
不下载、不联网：文件就在仓库里（`artifacts/tools/`）。
