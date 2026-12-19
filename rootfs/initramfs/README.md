# rootfs/initramfs —— 生产 initramfs（把 rootfs 供给起来的第一阶段）

这里的 `init` 和 `opt/` 是设备实际启动时用的 **initramfs**（不是 v168-ci `initfs/` 里
那个 Alpine rescue initramfs）：

```
boot.img = zimage64 shim + 追加 DTB + (本目录的 initramfs.cpio.gz)
  → 内核启动 → /init（本目录 init，busybox sh）
       ├─ 挂 proc/sys/dev、起日志/取证通道（ramoops、cache 分区镜像、看门狗）
       ├─ 等显示组件/面板起来，按需 online 其余 CPU
       ├─ 挂 userdata（mmcblk0p21）→ 找 rootfs 镜像：
       │      /mnt/data/v168/rootfs.img
       │      /mnt/data/local/tmp/v168-rootfs.img
       │      /mnt/data/local/tmp/rootfs.img
       │  → loop 挂到 /newroot
       ├─ 供给 rootfs（rootfs 供给：模块/单位/aux 脚本/adbd/console/klog/udev 规则…）
       └─ switch_root → Debian systemd
```

## 文件对应

| 本目录 | 设备上 / initramfs 中的位置 | 说明 |
| --- | --- | --- |
| `init` | `/init` | 主脚本（busybox sh，约 65 KB）；**语法必须先 `sh -n`**，写错会触发自动回 Android |
| `opt/*` | `/opt/*` | 供给用的单位/脚本；init 在挂好 rootfs 后按 `v168-adb2` / `v168-usb-watch2` / `v168-console` 等名单从 `/opt` 拷入 rootfs 并 enable |
| （构建产物） | `/bin/busybox` | 主工程 `tools/mkinitramfs.sh` 生成 busybox applet 软链后打成 `initramfs.cpio.gz` |

> `opt/` 里只保留了文本/源码文件；adbd 二进制（`adbd-debian34` / `adbd-fallback` /
> `adbd-old-v168-patched`）体积大且属于第三方二进制，**未入库**。init 会优先从
> `/mnt/data/local/tmp/adbd` 取 Debian 的 `adbd`，退路是 `/opt/adbd-debian34`，
> 再退到 `/opt/adbd-fallback`；实际出机 rootfs 里已有 `adbd 34.0.5-12`。

## 与 rootfs 的关系

init 负责的是"**把这套 Debian rootfs 供给起来并切过去**"：安装/更新单位与脚本、
把 `/mnt/data/local/tmp/*.ko` 刷进 `/lib/modules/$(uname -r)/`、把 adbd/gc 放进
`/usr/local/bin`、安装 `v168-gnssd`、v168-keyd 等、建 USB gadget 的前置条件，
然后切根。切过去之后由 Debian systemd 接管（`v168-*` 单元都在 rootfs 的
`/etc/systemd/system/` 里，源文件见 `../userspace/systemd/` 与 `opt/`）。

init 里还带有大量的取证/自愈逻辑（`v168-klog` 镜像、cache 双槽心跳、看门狗喂狗、
SMP 延迟上线、`BOOT_OK_DEADLINE`、`AUTO_REBOOT` 回 Android），这些是移植期踩坑的
直接产物，改动前请先读主工程 `docs/32-启动自愈.md` 与 `docs/04` 相关章节。

## 重新打包

主工程（`v168-linux-port`）里的 `tools/mkinitramfs.sh` 的做法：

1. `cp init /root/v168/initramfs/init`（本目录 `init`）；
2. 用 `busybox --list` 在 `initramfs/bin/` 里建全部 applet 软链（不要指望启动时
   `busybox --install`，本内核上会静默失败）；
3. `cd initramfs && find . -print0 | cpio --null -o -H newc | gzip -9 > initramfs.cpio.gz`。

然后按 `docs/7-不改LK启动Linux移植指南.md` / 主工程 `docs/42` 用 `mkzimage64` +
`pack_bootimg.py` 打进 boot.img（`ramdisk_addr=0x44000000`，DTB 写 `linux,initrd-end`）。
