# rootfs/debian13 —— V168 的 Debian 13 (trixie) arm64 rootfs 构建

在唯一的工作流 `.github/workflows/build.yml` 里**和两个 boot.img 一起构建**（同一个 job；模块树直接
复用该 job 里内核 step 的 `out/modtree/lib/modules`，不再单独编一次内核、也不再单独一个工作流）。
只出一份 **Debian 13 rootfs**（ext4 镜像，gzip）：内核模块 + USB 串口免密登录。
产物进同一个 artifact `v168-build`：`v168-debian13-rootfs.img.gz`、`rootfs-info.txt`。

## 里面有什么

| 内容 | 说明 |
| --- | --- |
| 基础系统 | `debootstrap --arch=arm64 --variant=minbase trixie` + `systemd`、`udev`、`kmod`、`util-linux`、`e2fsprogs`、`iproute2`、`ca-certificates`、`less`、`nano` 等（用 Debian 自己的 debootstrap 1.0.145 —— Ubuntu 24.04 自带的那份不认识 trixie） |
| 内核模块 | 内核分支（默认 `v168-7.0.10`）`make modules_install INSTALL_MOD_STRIP=1` 的全部 `.ko.zst` → `/lib/modules/<kver>/`，`depmod` 生成 `modules.dep/alises`（udev 按 modalias 自动 modprobe） |
| USB 串口 | `usr/local/sbin/v168-usbserial-up.sh`（configfs `acm.gs0` gadget → `/dev/ttyGS0`）+ `v168-usbserial.service` |
| 免密登录 | `serial-getty@ttyGS0.service.d/autologin.conf` → `agetty --autologin root`；`/etc/securetty` 加 `ttyGS0`；`passwd -d root` 兜底 |
| 其它 | `/etc/hostname=v168`、最小 `/etc/fstab`（root 由 initramfs `switch_root` 过来，不重挂） |

## 产物（artifact `v168-rootfs-debian13`）

- `v168-debian13-rootfs.img.gz` —— ext4（label `v168-rootfs`），默认 1536 MB；
- `rootfs-info.txt` —— 版本/模块数/大小/sha256/用法；
- `SHA256SUMS`。

## 用法

1. 设备上要有一个 **GPT partlabel 为 `linux`** 的分区（`/sys/class/block/*/uevent` 里 `PARTNAME=linux`；内核 `v168-7.0.10` 的 DTS 不用改）。
2. 解压写到那个分区（在 Android/Linux 侧 root）：
   ```sh
   gunzip -c v168-debian13-rootfs.img.gz | dd of=/dev/mmcblk0pN bs=4M
   # 或 fastboot flash linux v168-debian13-rootfs.img（先 gunzip）
   ```
3. `fastboot boot boot-linux-v168.img` —— 它的 DTB cmdline 带 `v168_rootfs=partlabel:linux`，
   initramfs 的 `init` 会按 partlabel 找那个分区、挂上、`switch_root` 进 Debian。
4. USB 插主机 → `/dev/ttyACM*` / COM 口：systemd 起来前能看到内核日志（`console=ttyGS0`），
   起来后直接是 **root shell**（`serial-getty@ttyGS0` 自动登录，免密码）。

## 手动构建

```sh
sudo bash rootfs/debian13/build-rootfs.sh out modtree/lib/modules
#   out/                      输出目录
#   modtree/lib/modules       内核 make modules_install 的输出（含 <kver>/ 目录）
#   环境变量：DEBIAN_SUITE=trixie DEBIAN_MIRROR=http://deb.debian.org/debian ROOTFS_SIZE_MB=1536
```

工作流里模块就是内核 step 的 `make modules_install INSTALL_MOD_STRIP=1`（`out/modtree/lib/modules`）。
rootfs 步骤 `continue-on-error: true`：它失败时两个 boot.img 照样上传（日志里看「构建 Debian 13 rootfs」步骤）。
