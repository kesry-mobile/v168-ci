# 13 · ROCKNIX（复古游戏系统）移植到 V168

- 日期：2026-12-24
- 内核分支：kernel `v168-rocknix-7.0.10`（以 `v168-7.0.10` 为基准，头 `d94c1a1d6`）
- 工作流：v168-ci `.github/workflows/rocknix.yml`（独立于 Debian 线的 `build.yml`）
- 状态：**CI 出包成功（首次全绿 run `51541214131`，最终工作流 run `51545821080`，artifact `v168-rocknix`），还没有上过真机**（见第 9 节）

## 1. 结论

群友想用 V168 玩复古游戏。V168 现在能跑主线 Linux + Debian 13，所以做法是：

1. 内核：从 `v168-7.0.10` 开一条 `v168-rocknix-7.0.10`，在 `v168_defconfig` 里补上 ROCKNIX 需要的选项；
2. 用户态：**不从头编 ROCKNIX**，直接用官方发布包里 H700 设备的 SYSTEM（H700 和 MT6737T 同为 4×Cortex-A53，
   用户态原样可用），只换掉与设备有关的部分：内核模块、WMT 固件、几份设备配置；
3. 出包：`rocknix.yml` 产出 `v168-rocknix-rootfs.simg`（刷 linux 分区）和 `boot-rocknix-v168.img`（刷 boot 分区）。

为什么不在 CI 里从源码编 ROCKNIX：它的构建系统（LibreELEC 那一套）要从工具链开始编几千个包，官方自己的 CI
拆成工具链 → 基础系统 → 模拟器 → Qt → 镜像六个阶段互相传产物，还要先给上游加一个 V168 设备。而 H700 镜像里
跟设备有关的只有内核、模块、固件和配置，换这些就够了。

## 2. ROCKNIX 怎么启动（核对过的源码与镜像）

依据：ROCKNIX 构建树 `next` 分支（2026-12-24）的 `packages/linux/package.mk`、`scripts/image`、`scripts/mkimage`、
`projects/ROCKNIX/packages/sysutils/busybox/scripts/{init,kernel-overlays-setup}`，以及官方发布包
`ROCKNIX-H700.aarch64-20261201.tar`（release `20261202`，sha256 `bf57666c…4edb`）解出来的实际文件。

- 发布包里有 `target/KERNEL`（arm64 Image，32.1 MB）和 `target/SYSTEM`（squashfs，zstd 级别 19、1 MiB 块，1.26 GB）。
- **initramfs 内嵌在 KERNEL 里**（`CONFIG_INITRAMFS_SOURCE` + `CONFIG_INITRAMFS_COMPRESSION_GZIP`）：busybox 的
  `init`、`e2fsck`、启动画面，共 69 个条目，解压后 7.67 MB，里面没有内核模块。所以挂根要用的功能都必须编在内核里。
- `init` 按 cmdline 的 `boot=` 找放 SYSTEM 的盘、`disk=` 找 `/storage`：`mount -o ro,loop` 把 `SYSTEM` 挂到
  `/sysroot`，检查 `/sysroot/usr/lib/kernel-overlays/base/lib/modules/$(uname -r)/` 存在，执行
  `kernel-overlays-setup`（把 SYSTEM 里的模块和固件软链到 `/run/kernel-overlays`，`/usr/lib/modules` 指过去），
  最后 `switch_root` 到 systemd。
- `boot=` / `disk=` 支持 `FOLDER=<分区>`：把分区挂上后，用分区里的 `rocknix_flash/` 和 `rocknix_storage/` 两个
  子目录分别当 `/flash` 和 `/storage`。V168 只有一个可用的 linux 分区，就用这种方式。
- 设备配置分两层，都是每次开机执行的脚本：平台层按 `/etc/os-release` 的 `HW_DEVICE` 选目录
  （`/usr/lib/autostart/quirks/platforms/<HW_DEVICE>/`），设备层按设备树的 `model` 选目录
  （`/usr/lib/autostart/quirks/devices/<model>/`，`model` 取自 `/proc/device-tree/model`）。平台层先跑。
- 这个发布包的合成器是 sway（`UI_SERVICE="sway.service essway.service"`），比 `next` 分支（已换成 kwin）旧，
  以发布包里的实际文件为准。

## 3. V168 上的布局与启动链

```
boot 分区   boot-rocknix-v168.img   Android boot image v0：kernel 段 = zimage64 shim + zlib(Image) + DTB，
                                       ramdisk 段 = ROCKNIX 的 initramfs.cpio.gz（2.9 MB）
                                       DTB /chosen：zimage64,cmdline-override = 下面的 cmdline，
                                       linux,initrd-start/end = 0x44000000 .. 0x44000000 + initramfs 大小
linux 分区  ext4，卷标 rocknix       fastboot flash linux v168-rocknix-rootfs.simg
  ├── README-v168.txt
  ├── rocknix_flash/
  │   ├── SYSTEM                    ROCKNIX 用户态（重新打过的 squashfs，只读，挂成根）
  │   └── KERNEL                    V168 的 Image（留档）
  └── rocknix_storage/              = /storage：roms / bios / 存档 / 设置
```

内核 cmdline（写进 DTB，boot.img 头里的 cmdline 只是哄原厂 LK 的 `bootopt=64S3,32N2,32N2`）：

```
boot=FOLDER=LABEL=rocknix disk=FOLDER=LABEL=rocknix console=tty0 loglevel=7 keep_bootcon printk.time=0
panic=10 consoleblank=0 fbcon=rotate:1 clk_ignore_unused pd_ignore_unused regulator_ignore_unused
mtk_wdt.nowayout=1 systemd.gpt_auto=false
```

启动顺序：原厂 LK 按 32 位协议跳进 shim（`0x40200000`）→ `smc 0x82000200` 切 AArch64 → 解压内核 →
内核从 DTB 拿到 cmdline 和 initramfs 的位置 → 解开 ROCKNIX 的 initramfs 并运行 `/init` → 按 `LABEL=rocknix`
找到 linux 分区、fsck、挂 squashfs → systemd → ROCKNIX 的 autostart（平台 quirk → 设备 quirk → common 脚本 →
`/storage/.config/autostart/*`）→ sway → EmulationStation。

`fbcon=rotate:1`：面板是 720×1280 竖屏，这个发布包的 `111-sway-init` 按 fbcon 的 `rotate` 值决定合成器输出转多少度
（1 = 90°）。设备 quirk `003-rotation` 每次开机把它重新写一遍，默认 1；要反过来在 `system.cfg` 里加 `v168.rotate=3`。

## 4. 内核分支 `v168-rocknix-7.0.10`

只有一个提交（`d94c1a1d6`，改 `arch/arm64/configs/v168_defconfig`），其余与 `v168-7.0.10`（`e3f439fdf9`）相同。
以后 `v168-7.0.10` 有修复就 cherry-pick 过来。

| 类别 | 选项 | 原因 |
| --- | --- | --- |
| initramfs 阶段必须内置 | `SQUASHFS=y`（+`ZSTD`、`XATTR`）、`OVERLAY_FS=y`、`VFAT_FS=y`、`EXFAT_FS=y`、`NTFS3_FS=y`、`MSDOS_PARTITION`、`EFI_PARTITION`、`FRAMEBUFFER_CONSOLE` | 挂根之前没有模块可用；`/tmp/cores` 等 `tmp-*.mount` 是 overlay。前四项原来是 `=m` |
| 模块不压缩 | 去掉 `MODULE_COMPRESS`、`MODULE_COMPRESS_ZSTD`、`MODULE_DECOMPRESS` | ROCKNIX 的 kmod 和 initramfs 里的 busybox `insmod` 只保证认未压缩的 `.ko`；官方 SYSTEM 里的模块也没有压缩 |
| 手柄 / 输入 | `HID=y`、`USB_HID=y`、`HIDRAW=y`、`HID_PID=y`、`INPUT_JOYDEV=y`、`INPUT_JOYSTICK=y`、`INPUT_FF_MEMLESS=y`、`INPUT_EVDEV=y`、`INPUT_UINPUT=y`；模块 `JOYSTICK_XPAD`、`HID_SONY`、`HID_NINTENDO`、`HID_STEAM`、`UHID` | 本机只有电源键和两个音量键，玩游戏要靠外接 USB / 蓝牙手柄（Xbox、DualShock、Switch Pro、Steam） |
| 蓝牙 | 模块 `BT_RFCOMM`、`BT_BNEP`、`BT_HIDP`、`BT_HCIBTUSB`；`RFKILL=y` | 蓝牙手柄和蓝牙音频的协议栈；本机蓝牙由 MTK CONNSYS 的模块提供 hci 设备 |
| 调度器 | `CPU_FREQ_GOV_POWERSAVE=y`、`CPU_FREQ_GOV_CONSERVATIVE=y`、`DEVFREQ_GOV_SIMPLE_ONDEMAND=y`（原为 `=m`） | ROCKNIX 的性能档位按名字写 governor，这些 governor 没有自动加载的途径 |
| 其它 | `BINFMT_MISC=y`、`TUN=m`、`WIREGUARD=m`、`ISO9660_FS=m`、`UDF_FS=m` | systemd-binfmt（box86/box64）、ROCKNIX 自带的 VPN、挂光盘镜像 |

CI 在 `make v168_defconfig` 之后立刻用 `rocknix/check_kernel_config.py` 核对展开后的 `.config`（42 项必须内置、
38 项必须存在、2 项必须关闭），缺一项就失败，避免以后改 defconfig 时把 ROCKNIX 要的选项弄丢。

没有改的：`PREEMPT` / `HZ`（ROCKNIX 参考配置是 `PREEMPT=y`、`HZ=300`，本机没有验证过，先不动）、`DRM_PANFROST`
仍是模块（udev 按 modalias 自动加载）。

## 5. 对官方 SYSTEM 的改动

全部由 `rocknix/build-rootfs.sh` 完成，改动点都有断言（上游改了文件结构会直接报错，不会悄悄打出一个不对的镜像）。

| 改动 | 内容 | 原因 |
| --- | --- | --- |
| 内核模块 | 删掉 `usr/lib/kernel-overlays/base/lib/modules/7.2.0`（H700 内核的 52 个模块），换成 V168 内核的模块树，重新 `depmod` | initramfs 会检查 `<内核版本>` 目录；模块必须和 boot.img 里的内核一致 |
| WMT 固件 | `artifacts/wmt/firmware` → `usr/lib/kernel-overlays/base/lib/firmware/`（15 个文件，含 `WMT_SOC.cfg`、`WIFI_RAM_CODE_6735`、`nvram/WIFI`） | 内核的 WMT 驱动写死从 `/etc/firmware` 读；ROCKNIX 的 `/etc/firmware`、`/usr/lib/firmware` 都是指向 `/run/kernel-overlays/firmware` 的软链，initramfs 在 `switch_root` 前把 kernel overlay 里的 `lib/firmware` 软链到那里 |
| Wi-Fi / 蓝牙用户态 | `/usr/sbin/wmtctl`、`v168-wmt.service`、`v168-wifi.service` 及脚本 | 没有它 `wlan_gen2` 不会 probe，`wlan0` 不出现（见 0-progress 第 73 条） |
| 设备 quirk | `/usr/lib/autostart/quirks/devices/V168 (minimal)/`（目录名 = 设备树 model） | 覆盖 H700 平台 quirk 里的设备相关值，见下表 |
| 扩容 | `v168-growfs.service`：第一次开机对 linux 分区 `resize2fs` | 刷进去的 simg 只比内容大一点；ROCKNIX 自带的 `fs-resize` 是改分区表的，不能用 |
| 默认设置 | `usr/config/system/configs/system.cfg`：主机名 `V168`、`updates.enabled=0`、`wifi.enabled=1`、`system.suspend.enable=0`、`system.shutdown_delay=0`、时区 `Asia/Shanghai`、`wifi.country=CN`、`gpu.driver=panfrost` | 第一次开机拷到 `/storage/.config`，成为用户的初始设置 |
| 停用 | `installtointernal`、`rocknix-update`、`updateabl` 换成拒绝执行的桩；mask `fs-resize.service` | `installtointernal` / `fs-resize` 会重写分区表；在线更新会用官方 H700 的 KERNEL/SYSTEM 覆盖掉 V168 的模块和配置 |
| automount | `find_games` 里跳过 `mmcblk0` | 它会把 blkid 认得出的 ext4/fat/ntfs 分区当游戏盘挂到 `/storage/games`，eMMC 上是 Android 分区和本机自己的 linux 分区；TF 卡（`mmcblk1`）不受影响 |
| os-release | `HW_CPU` 改为 `MediaTek MT6737T (V168, ROCKNIX port)`；**`HW_DEVICE` 保持 `H700`** | 平台 quirk（4×A53 的性能档位、音频延迟、调度器）和可下载的模拟器包都按 `HW_DEVICE` 选 |

设备 quirk 的四个脚本：

| 脚本 | 做什么 |
| --- | --- |
| `001-device_config` | 写 `/storage/.config/profile.d/400-device_config`（温度传感器改到 `thermal_zone0`、关掉 H700 的 GPU 超频、声明有触摸屏）和 `410-gpu_freq`（GPU devfreq 节点改成 `13040000.gpu`） |
| `002-gpu_driver` | `gpu.driver` 默认 `panfrost`（Mali-T720 是 Midgard，H700 镜像自带的 libmali 只认 Bifrost） |
| `003-rotation` | 按 `v168.rotate`（默认 1）写 `/sys/class/graphics/fbcon/rotate` |
| `030-suspend_mode` | 第一次开机把 suspend 模式从 `mem` 改成 `off`（本机没有做休眠），留标记后不再改 |

另外 `usr/config/autostart/v168-sway-touch`（第一次开机拷到 `/storage/.config/autostart/`）在 sway 配置生成后追加
`input type:touch map_to_output DSI-1`，让触摸坐标跟着输出旋转。

## 6. 刷机

前提：设备已经按 Debian 线的方法分好区（有 `linux` 分区，约 9.5 GiB）。

```
fastboot flash linux v168-rocknix-rootfs.simg     # 会盖掉 linux 分区上的 Debian
fastboot flash boot boot-rocknix-v168.img
```

只想试一次、不改 boot 分区：`fastboot boot boot-rocknix-v168.img`。

回到 Debian：`fastboot flash linux v168-debian13-rootfs.simg`，再刷回 `boot-linux-v168.img`。

第一次开机会慢一些（拷默认设置、建库缓存、`resize2fs`）。游戏放到 `rocknix_storage/roms/<平台>/`，或插 TF 卡 / U 盘
（自动挂到 `/storage/games`）。默认 root 密码 `rocknix`（ROCKNIX 的默认值）。

## 7. 工作流与产物

`rocknix.yml`：手动触发，或 push 到 `main` 且改了 `rocknix/**`、`zimage64/**`、`wmt/**`、固件目录时自动触发。

| job | artifact | 内容 |
| --- | --- | --- |
| `kernel` | `v168-rocknix-kernel` | `Image`、`v168.dtb`、`modules.tgz`、`wmtctl`、`mkzimage64`、`kernel.config`、`kernel-info.txt`、`kernel-build.log` |
| `rocknix` | `v168-rocknix` | `boot-rocknix-v168.img`、`v168-rocknix-rootfs.simg`、`kernel.shim`、`v168-rocknix.dtb`、`initramfs.cpio.gz`、`rocknix-info.txt`、`rocknix-rootfs-info.txt`、`SHA256SUMS`、`rocknix-rootfs.log` |

手动触发可以换内核分支、官方发布包的 tag 和文件名。文件名必须是 initramfs 以 gzip 内嵌的 aarch64 设备包
（H700、RK3399、SDM845、SM8250 等是这样；RK3566、S922X、RK3576 用的是 LZO，`extract_initramfs.py` 认不出来），
换设备时 `build-rootfs.sh` 里按 H700 调过的几处（os-release、默认设置的键名、平台 quirk 的值）要重新核对。

## 8. 和 Debian 线的差异

- 内核：`v168-rocknix-7.0.10` 比 `v168-7.0.10` 多一个 defconfig 提交；ccache 单独一份，互不恢复。
- boot.img：Debian 的 `boot-linux-v168.img` 不带 ramdisk，内核自己按 `root=PARTLABEL=linux` 挂根；ROCKNIX 的
  `boot-rocknix-v168.img` 带 ROCKNIX 的 initramfs，由它挂 squashfs 再交给 systemd。
- 用户态里的 V168 适配（WMT、Wi-Fi 上电）是同一套脚本，路径从 `/usr/local/sbin`、`/sbin` 改成了 `/usr/sbin`。

## 8.1 产物（2026-12-24）

| 文件 | 大小 | sha256 |
| --- | --- | --- |
| `boot-rocknix-v168.img` | 10,817,536 B（boot 分区上限 16,777,216） | `5095f21a…84f1` |
| `v168-rocknix-rootfs.simg` | 1,286,386,976 B（对应 ext4 镜像 1,602,224,128 B） | `d93f2f36…b7da` |
| `initramfs.cpio.gz` | 2,891,338 B | `39e03d1e…efda` |
| `kernel.shim` | 7,923,639 B | `86be86fe…fbc8` |
| `v168-rocknix.dtb` | 28,855 B | `b5a68b50…43f4` |

哈希取自最终工作流（v168-ci `e1bad40`）的 run `51545821080`；同一份源码每次构建的哈希都不同（squashfs / ext4 里有构建时间），
比对内容时看大小和下面的核对项。首次全绿是 run `51541214131`（v168-ci `8815c32`），大小与下表一致。

内核：`v168-rocknix-7.0.10@d94c1a1d6`，`v168_defconfig`，`check_kernel_config` 全部满足（42 / 38 / 2 项）；
`Image` 18,749,448 B（Debian 线 18,212,872 B），模块 310 个（Debian 线 297 个）。重新打出来的 `SYSTEM` 1,267,662,848 B。
冷编译 19 分钟（kernel job），ccache 命中后 kernel job 约 2 分钟、`rocknix` job 约 6 分钟（其中 `mksquashfs` 约 3.5 分钟）。

出包后做过的核对（只证明包的内容对，不证明能在机器上跑）：

- CI 里 `build-rootfs.sh` 的自检全部通过：squashfs 里有 `7.0.10+` 的模块目录且没有别的内核版本、有
  `devices/V168 (minimal)` quirk 目录、有 WMT 固件、`/etc/firmware` 软链还在、三个服务有启用链接、没有
  `.please_resize_me`；simg 头的总块数 × 4096 等于 ext4 镜像大小。
- 把 run `51541214131` 的 artifact 下载回来解包（`rocknix` job 的步骤与最终工作流相同）：`boot-rocknix-v168.img` 头部 `kernel_addr 0x40200000` / `ramdisk_addr 0x44000000` /
  `tags_addr 0x4e000000` / 页大小 2048 / cmdline `bootopt=64S3,32N2,32N2`；kernel 段与 `kernel.shim` 逐字节相同，
  ramdisk 段与 `initramfs.cpio.gz` 逐字节相同；shim 里追加的 DTB 与 `v168-rocknix.dtb` 相同。
- DTB：`model = "V168 (minimal)"`（和 quirk 目录名一致）；`/chosen/zimage64,cmdline-override` 是第 3 节那条；
  `/chosen/linux,initrd-start/end` = `0x44000000 .. 0x442c1e4a`，正好是 initramfs 的 2,891,338 字节。
- 编出来的内核 `.config`：`SQUASHFS=y`、`SQUASHFS_ZSTD=y`、`OVERLAY_FS=y`、`EXFAT_FS=y`、`USB_HID=y`、
  `INPUT_UINPUT=y`、`NTFS3_FS=y`、`MODULE_COMPRESS` 未开、`CMDLINE_FORCE` 未开。

## 9. 已知限制与待验证（都没有上过真机）

1. **GPU**：Mali-T720 走 panfrost + mesa 在 V168 上没有验证过（Debian 线只验证过显示）。设备树里 GPU 节点没有 OPP 表，
   panfrost 不会注册 devfreq。sway 和 EmulationStation 需要 GLES；如果 GPU 起不来，界面出不来。
2. **音频**：ALSA 声卡 `mt6735mt6328` 在 V168 上没有验证过，ROCKNIX 默认走 pipewire。
3. **休眠 / 电源键**：没有做 suspend，第一次开机把 suspend 模式设成 `off`；ROCKNIX 的 logind 默认
   `HandlePowerKey=suspend`，改完之后按电源键不会休眠，是否弹出 ROCKNIX 的电源菜单要看 `rocknix-hotkey` 的行为。
   长按电源键的硬件复位不受影响。
4. **旋转方向**：`fbcon=rotate:1` 是猜的方向；如果界面上下颠倒，在 `system.cfg` 里加 `v168.rotate=3`。
5. **输入**：本机只有电源键、音量上下和一个侧键，没有摇杆和 ABXY；需要 USB（OTG 转 host）或蓝牙手柄。
   蓝牙在 V168 上还没有验证过（内核侧 `MTK_COMBO_BT` 已编出）。
6. **Wi-Fi 出现的时间**：`wlan0` 要等 `v168-wmt` / `v168-wifi` 两个服务跑完才出现（十几秒到半分钟）；
   ROCKNIX 用 NetworkManager，默认 `wifi.enabled=1`，应能自动接管，但开机时 `wifictl enable` 可能早于 `wlan0` 出现。
7. **温度传感器**：quirk 里指向 `thermal_zone0`，没有核对过它是不是 SoC 温度。
8. **语言**：界面默认仍是英文（`system.language=en_US`），没有验证中文字体和翻译是否齐全，可以在界面里改。
9. 在线更新、`installtointernal`、ABL 更新都被停用；要升级只能用新的官方包重新出包。
10. `automount` 的 eMMC 跳过靠补丁脚本；ROCKNIX 自己的判断是「有 `mmcblk0boot0` 就当 Android 设备」，
    两个条件只要有一个成立就不会挂错。

## 10. 下一步

1. 上真机：`fastboot boot boot-rocknix-v168.img` + 刷 simg，看屏幕上的内核日志能不能走到 ROCKNIX 的启动画面和 sway；
   进不去时先看停在哪个阶段（内核日志 → `rocknix-splash` → systemd → sway）。
2. 进系统后逐项核对第 9 节：`glxinfo`/`es2_info` 看 panfrost，`aplay -l` 看声卡，`ip a` 看 `wlan0`，接手柄看 `/dev/input`。
3. 确认可用后：在 Debian 线的 `docs/0-progress.md` 记录结果，把设备 quirk 的几个猜测值（旋转方向、温度 zone）改对。
