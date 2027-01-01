# 13 · ROCKNIX（复古游戏系统）移植到 V168

- 日期：2026-12-24
- 内核分支：kernel `v168-rocknix-7.0.10`（以 `v168-7.0.10` 为基准，头 `6e22c585c`）
- 工作流：v168-ci `.github/workflows/rocknix.yml`（独立于 Debian 线的 `build.yml`）
- 状态：主界面 GPU 渲染、横屏、Wi-Fi、蓝牙/OTG 手柄、声音、PortMaster、Switch HOS 风格 UI（第 148–154 条，真机热挂载逐项验收通过）均可用；最新全绿 CI 为 run `52996894581`（v168-ci `main` `035f1e5`，内核 `6e22c585c`，含第 155 条 NCP1854 OTG 5V 与 xpad XUSB 启动包修复，见 11.23.4），**第 155 条内核修复尚未刷机真机验证**。11.11–11.15 为历史版本，后续 11.16–11.23 覆盖最新状态；详见各节。

## 1. 结论

群友想用 V168 玩复古游戏。V168 现在能跑主线 Linux + Debian 13，所以做法是：

1. 内核：从 `v168-7.0.10` 开一条 `v168-rocknix-7.0.10`，在 `v168_defconfig` 里补上 ROCKNIX 需要的选项；
2. 用户态：**不从头编 ROCKNIX**，直接用官方发布包里 H700 设备的 SYSTEM（H700 和 MT6737T 同为 4×Cortex-A53，
   用户态原样可用），只换掉与设备有关的部分：内核模块、WMT 固件、几份设备配置；
3. 出包：`rocknix.yml` 产出 `v168-rocknix-rootfs.simg`（刷 linux 分区）和 `boot-rocknix-v168.img`（刷 boot 分区）。

第二轮（同一天）按用户要求补了三件事：Port 游戏（ROCKNIX 自带 PortMaster，见第 5.1 节）、界面默认简体中文（第 5.2 节）、
主题（镜像内置 Art Book Next，中文下自动换用中文字体，第 5.2 节）。

为什么不在 CI 里从源码编 ROCKNIX：它的构建系统（LibreELEC 那一套）要从工具链开始编几千个包，官方自己的 CI
拆成工具链 → 基础系统 → 模拟器 → Qt → 镜像六个阶段互相传产物，还要先给上游加一个 V168 设备。而 H700 镜像里
跟设备有关的只有内核、模块、固件和配置，换这些就够了。

### 1.1 内核分支约束（2026-12-26 与用户对齐）

内核分支 `v168-rocknix-7.0.10` 是从 `v168-7.0.10`（`e3f439fdf`）分出的 **ROCKNIX 专用分支**，与 Debian 线共用的 `v168-7.0.10`、`v168-7.3.9` 互不干扰。
用户确认（2026-12-26）：**ROCKNIX 的改动可以改 `v168-rocknix-7.0.10` 这个专用分支；不要动共用分支（`v168-7.0.10`、`v168-7.3.9`）。**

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

只有两个提交（`d94c1a1d6`、`4146f6e8f`，都只改 `arch/arm64/configs/v168_defconfig`），其余与 `v168-7.0.10`（`e3f439fdf9`）相同。
以后 `v168-7.0.10` 有修复就 cherry-pick 过来。

| 类别 | 选项 | 原因 |
| --- | --- | --- |
| initramfs 阶段必须内置 | `SQUASHFS=y`（+`ZSTD`、`XATTR`）、`OVERLAY_FS=y`、`VFAT_FS=y`、`EXFAT_FS=y`、`NTFS3_FS=y`、`MSDOS_PARTITION`、`EFI_PARTITION`、`FRAMEBUFFER_CONSOLE` | 挂根之前没有模块可用；`/tmp/cores` 等 `tmp-*.mount` 是 overlay。前四项原来是 `=m` |
| PortMaster / FUSE | `FUSE_FS=y`（原为 `=m`） | PortMaster 的端口包、运行时（`.squashfs`）和 AppImage 形式的端口要用 `/dev/fuse`；fuse 是 misc 设备，没有 modalias 让 udev 按需加载，ROCKNIX 里也没有地方去 `modprobe` 它 |
| 模块不压缩 | 去掉 `MODULE_COMPRESS`、`MODULE_COMPRESS_ZSTD`、`MODULE_DECOMPRESS` | ROCKNIX 的 kmod 和 initramfs 里的 busybox `insmod` 只保证认未压缩的 `.ko`；官方 SYSTEM 里的模块也没有压缩 |
| 手柄 / 输入 | `HID=y`、`USB_HID=y`、`HIDRAW=y`、`HID_PID=y`、`INPUT_JOYDEV=y`、`INPUT_JOYSTICK=y`、`INPUT_FF_MEMLESS=y`、`INPUT_EVDEV=y`、`INPUT_UINPUT=y`；模块 `JOYSTICK_XPAD`、`HID_SONY`、`HID_NINTENDO`、`HID_STEAM`、`UHID` | 本机只有电源键和两个音量键，玩游戏要靠外接 USB / 蓝牙手柄（Xbox、DualShock、Switch Pro、Steam） |
| 蓝牙 | 模块 `BT_RFCOMM`、`BT_BNEP`、`BT_HIDP`、`BT_HCIBTUSB`；`RFKILL=y` | 蓝牙手柄和蓝牙音频的协议栈；本机蓝牙由 MTK CONNSYS 的模块提供 hci 设备 |
| 调度器 | `CPU_FREQ_GOV_POWERSAVE=y`、`CPU_FREQ_GOV_CONSERVATIVE=y`、`DEVFREQ_GOV_SIMPLE_ONDEMAND=y`（原为 `=m`） | ROCKNIX 的性能档位按名字写 governor，这些 governor 没有自动加载的途径 |
| 其它 | `BINFMT_MISC=y`、`TUN=m`、`WIREGUARD=m`、`ISO9660_FS=m`、`UDF_FS=m` | systemd-binfmt（box86/box64）、ROCKNIX 自带的 VPN、挂光盘镜像 |

CI 在 `make v168_defconfig` 之后立刻用 `rocknix/check_kernel_config.py` 核对展开后的 `.config`（43 项必须内置、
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
| 默认设置 | `usr/config/system/configs/system.cfg`：主机名 `V168`、`updates.enabled=0`、`wifi.enabled=1`、`system.suspend.enable=0`、`system.shutdown_delay=0`、时区 `Asia/Shanghai`、`wifi.country=CN`、`gpu.driver=panfrost`、`system.language=zh_CN` | 第一次开机拷到 `/storage/.config`，成为用户的初始设置 |
| RetroArch 中文 | `usr/config/retroarch/retroarch.cfg`：`user_language = "12"`（简体中文），`ozone_font`、`xmb_font`、`video_font_path` 指向 `NotoSansCJKsc-Regular.otf` | RetroArch 的菜单语言不跟着 `system.language` 走，默认英文；它的默认字体里没有汉字 |
| 社区主题 | `/usr/share/themes/` 下多 5 个主题和清单 `v168-theme-sets.txt`；`es_settings.cfg` 的 `ThemeSet` 设为 `Alekfull-NX` | 用户要求内置常用主题，默认用 Switch 风格的（第 5.3 节） |
| 触摸手柄 | `/usr/share/retroarch-overlays/gamepads/gba_easy_touch/`（含 `v168-touch.cfg`）；默认 `global.bezel=none`、`global.overlayset=…v168-touch.cfg`；`retroarch.cfg` 的 `menu_driver` 改为 `materialui`，加 `input_overlay_hide_when_gamepad_connected` | 本机没有游戏按键（第 5.4 节） |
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

## 5.1 Port 游戏（PortMaster）

ROCKNIX 自带 PortMaster，官方 H700 镜像里核对过的文件：

- `/usr/config/PortMaster/release/PortMaster.zip`（24.1 MB，PortMaster 本体，离线就在镜像里）和
  `/usr/bin/start_portmaster.sh`。第一次从 EmulationStation 的「Ports」里进 PortMaster 时，它把自己解压到
  `/storage/roms/ports/PortMaster/`，之后从这个界面下载、安装、启动端口游戏。
- x86 游戏的转译层：`/usr/bin/box64`、`/usr/bin/box86`，以及 `/etc/binfmt.d/` 里登记的 binfmt 规则
  （直接执行 x86 / x86_64 程序时自动走转译；要内核的 `BINFMT_MISC`，已内置）。
- 配套工具：`gptokeyb`（手柄映射成键盘鼠标）、`xterm`、`python3`、`7z`，以及给端口用的兼容库 `/usr/lib/compat/`。

V168 版的调整（`overlay/usr/bin/start_portmaster.sh` 覆盖官方脚本）：

- PortMaster 本体仍用官方镜像里的 `PortMaster.zip`（24 MB，离线就在 rootfs 里），第一次启动时本地解压到
  `/storage/roms/ports/PortMaster/`（不下载本体），**解压后立即 `chmod -R a+rwX`**（原版在 `PortMaster.sh` 里才补权限，
  导致它前面的 `pmsplash` 调用 `love.aarch64` 时报 `Permission denied`）。
- 启动时通过 `PORTMASTER_CMDS` 给 `pugwash` 传 **`--no-check`**：跳过 `pugwash` 对 GitHub `version.json` 的版本检查，以及
  harbourmaster 对 `PortMaster-Info` 的 `ports_info.json` 和封面图片的启动拉取（实机 `log.txt` 里这部分全部 `Read timed out` /
  `Connection reset`，界面一直卡在“下载中”）。`--no-check` 只关自动检查，不像 `--offline` 那样禁止用户手动安装游戏。

使用上要知道的：

- 端口游戏本身不在镜像里，可以由用户把自己本地已有的端口包放进 `/storage/roms/ports/` 或 PortMaster 的 `autoinstall` 目录，也可以在联网时从界面下载。
- 端口分架构：优先选带 `aarch64` 的；只有 `x86_64` 版本的走 box64，速度会打折扣。4×A53 + Mali-T720 跑得动
  2D 和轻量 3D 的端口，大型 3D 游戏不现实。
- 内核这边需要的都已就位：squashfs 和 loop（运行时是 `.squashfs` 镜像）、`FUSE_FS`、`BINFMT_MISC`、`INPUT_UINPUT`
  （给 gptokeyb）。这些只核对过「编出来了」，没有实际装过端口来验证。

## 5.2 中文界面与主题

- **语言**：默认设置 `system.language=zh_CN`。EmulationStation 自带简体中文翻译
  （`usr/config/locale/zh_CN/LC_MESSAGES/emulationstation2.mo`，1471 条里译了 1229 条，约 84%，没译到的会显示英文）。
  第一次开机时 `es_settings` 用镜像里的 `zh_CN` locale 数据生成 `zh_CN.UTF-8`，并把 `LANG` 传给 EmulationStation。
- **字体**：镜像自带 `NotoSansCJKsc-Regular.otf`。EmulationStation 在主字体缺字时用它补字；内置主题在语言为中文时
  整体换成这个字体（见下）。RetroArch 的菜单（游戏里按快捷键进的那个）不跟着系统语言走，所以另外把它的默认
  `retroarch.cfg` 改成简体中文，并把 ozone 菜单、XMB 菜单和屏幕提示的字体换成 Noto Sans CJK SC。
- **主题**：镜像内置 ROCKNIX 自带的 Art Book Next（`/usr/share/themes/es-theme-art-book-next`），以及 Switch 风格的
  **New-Switch2**（`v168-ci/themes/New-Switch2`，**默认主题**）和下节的 5 个社区主题。New-Switch2 配合 V168 定制 ES 的
  C++ 原生 Switch 首页与封面网格列表渲染（见 11.16），菜单、顶栏和底部帮助提示统一用 Noto Sans CJK SC。Art Book Next 的
  `fonts.xml` 里有 `lang="zh"` 一段，切回它时中文也能正常显示。

以上都是对着镜像文件和 EmulationStation 源码（主题按 `system.language` 取语言）核对出来的；实际显示效果、
哪些地方还会出现英文，要上真机才能确认。

## 5.3 社区主题

除了默认主题 **New-Switch2**（仓库 `themes/New-Switch2`，随定制 ES 的 Switch UI 内置）和 ROCKNIX 自带的 Art Book Next，
镜像里还装了 5 个社区主题（清单在 `rocknix/themes.list`，每个固定一个提交和压缩包的 sha256，由 `rocknix/fetch-themes.sh`
下载后装进 `/usr/share/themes/`）。在「UI 设置 > 主题」里切到非 New-Switch2 主题时，定制 ES 自动退回原主题轮播/列表，不套用 Switch 自绘：

| 主题 | 风格 | 大小 | 来源 |
| --- | --- | --- | --- |
| **Alekfull-NX** | Switch 风格社区主题，作者注明灵感来自 Switch 界面 | 194 MB | `fagnerpc/Alekfull-NX` |
| Alekfull-ARTFLIX | Netflix 式的封面墙 | 400 MB | `fagnerpc/Alekfull-ARTFLIX` |
| Epic Noir | 深色的经典主题 | 31 MB | `c64-dev/es-theme-epicnoir` |
| Retrofix | 复古海报风 | 94 MB | `20GotoTen/es-theme-retrofix` |
| Colorful Simplified | 轻量的图标风 | 35 MB | `anthonycaccese/colorful-simplified-es` |

- **怎么挑的**：ROCKNIX 的 EmulationStation 与 Batocera 同源（ROCKNIX wiki「Themes」页说明可以用 Batocera 的主题），
  所以在 Batocera 官方主题列表（也是 EmulationStation 里「下载主题」用的那份）里按 GitHub 星数从高到低挑，去掉已内置的
  Art Book Next，再去掉单个超过 400 MB 的 Ckau-Book（1096 MB）和 PlayStation-X（950 MB），它们主要是视频。
  要换主题，改 `rocknix/themes.list` 里对应的一行（提交和 sha256 用 `fetch-themes.sh … --record-sha256` 生成）。
- **默认主题**是 **New-Switch2**（`es_settings.cfg` 里 `ThemeSet=New-Switch2`），走 11.16 的定制 ES 原生 Switch UI；
  旧 `/storage` 升级后由 `v168-ui-prefs` v5 一次性切到它。Alekfull-NX 等社区主题保留可选：其 1080p / 720p / 540p 三档里
  构建时把 720p 挪到最前（面板是 1280×720）。换主题在「UI 设置 > 主题」里改。
- **EmulationStation 怎么找到它们**：它只扫用户目录（`/storage/.config/emulationstation/themes`、`/storage/roms/themes`），
  不扫只读系统里的 `/usr/share/themes`。ROCKNIX 自己只给默认主题做了一个叫 `system-theme` 的软链；V168 的设备 quirk
  `001-device_config` 每次开机按 `/usr/share/themes/v168-theme-sets.txt` 把 6 个主题都软链过去。
- **中文**：这些主题自带的字体里没有汉字。EmulationStation 在字体缺字时会用回退字体补字（源码 `Font.cpp` 的
  `getFallbackFontPaths`，第一候选是 `DroidSansFallbackFull.ttf`），ROCKNIX 把这个文件换成指向 Noto Sans CJK SC 的软链，
  所以中文应能显示，只是字形和主题自带字体不一致。

## 5.4 触摸

V168 没有游戏按键（只有电源、音量上下和一个侧键），全靠触摸屏（Goodix GT917s）操作：

- **驱动**：内核里的 Goodix 触摸驱动是模块（`goodix_ts.ko`），设备树里有触摸节点，udev 按设备标识自动加载。
  Debian 线在真机上见过驱动注册设备的日志（`docs/0-progress.md` 第 46 条的「input: Goodix」），但没有记录过触摸坐标是否正确。
- **系统界面**：sway 在程序不支持触摸时把触摸当成鼠标（源码 `cursor.c` 的 `simulating_pointer_from_touch`）；
  EmulationStation 把触摸当成点击（源码 `InputManager.cpp`：单击 = 确定，SDL 给触摸屏生成的右键 = 返回），
  列表可以拖着滚动。打字用 ROCKNIX 自带的屏幕键盘。
- **玩游戏**：RetroArch 的复古游戏用屏幕上的虚拟手柄。ROCKNIX 镜像里只有装饰用的覆盖层，没有触摸手柄，
  所以构建时从同一个仓库（`libretro/common-overlays`）取了 `gamepads/gba_easy_touch`，把其中横屏的一组做成
  `usr/share/retroarch-overlays/gamepads/gba_easy_touch/v168-touch.cfg`：方向键（含四个斜角）、A / B、L / R / L2 / R2、
  开始、选择、快进和菜单键，共 22 个按键区。
- **默认设置**：`global.bezel=none`、`global.overlayset` 指向这个文件。ROCKNIX 每次启动游戏都会按这两项重写 RetroArch 的
  覆盖层设置，装饰边框和虚拟手柄在 RetroArch 里是同一个东西，只能二选一。RetroArch 的菜单从 ozone 换成按触屏设计的
  materialui（ozone 不认触摸），这样按虚拟手柄上的菜单键之后能用手指操作；接上 USB / 蓝牙手柄后覆盖层自动隐藏。

没有覆盖到的：独立模拟器（如 DuckStation、PPSSPP 的独立版）和 PortMaster 端口没有虚拟手柄，需要外接手柄；
EmulationStation 以外的 ROCKNIX 界面（例如 RetroArch 以外的设置菜单）能否全部用触摸完成，没有验证过。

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

## 6.0 黑屏时怎么排查

镜像里自带两条不需要额外工具的排查通道（第一次实机启动黑屏之后加的）。**2026-12-29 起 USB 口改为 OTG 角色管理（见 11.11），不再提供 USB 串口和 RNDIS 网络**；需要 ssh 时走 Wi-Fi（ROCKNIX 默认开启 ssh，用户 `root`、密码 `ROCKNIX`，地址看 `ip a` 里的 `wlan0`）。

1. **屏幕进度行**：initramfs 的 init 每做完一步往内核日志打一行 `v168-initramfs: <步骤> 完成`，每次 mount、bind、卸载、
   重新挂载也各打一行，切换到 systemd 之前打 `v168-initramfs: 所有步骤完成，切换到 systemd`。界面正常启动后这些行会被盖掉；
   卡在 initramfs 里时，屏幕最后一行就是卡住的位置。initramfs 同时跳过了换控制台字体和清屏画图标两步
   （第二次实机启动时屏幕上没有看到第一版的进度行，而这一段里唯一会清屏的是画图标那一步），内核以 `ignore_loglevel`、
   systemd 以 `log_target=kmsg` 运行，启动过程和报错都留在屏幕上。
   （由 `rocknix/patch-initramfs.py` 加到官方 initramfs 上。）
2. **屏幕诊断页**：`v168-boot-status.service` 在界面（EmulationStation）5 分钟内没有稳定运行时，停掉 sway，
   把这些信息打到屏幕上并保存到 `/storage/v168/`：没起来的服务、关键服务的状态、图形状态（`/dev/dri`、panfrost）、
   内核日志末尾、系统日志里的错误、sway 日志末尾。

另外，如果 Mali-T720 的内核驱动（panfrost）没有起来（没有 `/dev/dri/renderD128`），设备 quirk 会给 sway 和 EmulationStation
加上软件渲染的设置（sway 用 pixman，EmulationStation 用 `LIBGL_ALWAYS_SOFTWARE=1`）。这样界面能出来，但会明显变慢。

## 6.1 调试版 boot.img（已移除）

2026-12-29 去掉 USB 串口后，`rocknix.yml` 的 `debug_boot` 输入、`v168-rocknix-debug` 调试版 boot.img（cmdline 加
`console=ttyGS0` / `systemd.debug_shell=ttyGS0`，依赖 initramfs 里的 CDC-ACM 串口）和 `patch-initramfs.py` 里的
USB 串口 gadget（`MARK_USB`、`usb-conn-gpio.ko` 注入）已一并删除。进不去系统时用 6.0 的两条通道
（屏幕进度行 / `v168-boot-status` 诊断页 + `/cache/v168/boot.log`）。历史上调试版用 `fastboot boot` 引导，
2026-12-24 试过一次没拿到串口日志、原因未查清，所以后来才有了 6.0 的通道。

## 6.2 盘号不固定

插着 TF 卡开机时，eMMC 可能是 `mmcblk0` 也可能是 `mmcblk1`（块设备按驱动注册的先后编号）。第一次实机启动的日志里
linux 分区是 `/dev/mmcblk1p24`。所以镜像里找 rootfs 只按 ext4 卷标 `rocknix`（cmdline 的 `boot=FOLDER=LABEL=rocknix
disk=FOLDER=LABEL=rocknix`），扩容脚本按 `/storage` 的挂载来源找设备，automount 跳过的是 `/storage` 所在的那个盘；
都不写死盘号。

## 7. 工作流与产物

`rocknix.yml`：手动触发，或 push 到 `main` 且改了 `rocknix/**`、`zimage64/**`、`wmt/**`、固件目录时自动触发。

产物大小：`v168-rocknix-rootfs.simg` 当前约 2.25 GB（2.10 GiB；2026-12-27 run `52121198057` 为
2,250,782,704 B），刷写比不带社区主题时慢一倍左右。正式发版（`release.yml`）里的文件名为
`boot-rocknix-7.0.10.img`、`rootfs-rocknix-7.0.10.simg`、`rootfs-rocknix-7.0.10.img`；
后两者超过 GitHub Release 单附件 2 GiB 上限，会按 1900 MiB 分卷（见 [14-release.md](14-release.md)）。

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
| `boot-rocknix-v168.img` | 10,936,320 B（boot 分区上限 16,777,216） | `bb9ff21e…18bbf` |
| `v168-rocknix-rootfs.simg` | 1,989,932,836 B | `1c0ef81a…514fa` |
| `initramfs.cpio.gz` | 2,891,338 B | `39e03d1e…efda` |
| `kernel.shim` | 7,923,639 B | `86be86fe…fbc8` |
| `v168-rocknix.dtb` | 28,855 B | `b5a68b50…43f4` |

哈希取自 run `51965130918`（v168-ci `7b6948c`，内核 `0997cb5d8`）；同一份源码每次构建的哈希都不同（squashfs / ext4 里有构建时间），
比对内容时看大小和下面的核对项。此前的全绿：run `51541214131`（首次，v168-ci `8815c32`）、`51545821080`（`e1bad40`）、
`51552117786`（`08cea1b`，还没有社区主题和触摸手柄，rootfs simg 是 1,286,440,224 B）、`51562089350`（`90a5357`，
用户第一次实机启动刷的就是这个 run 的产物）、`51586186275`（`3b60c03`，用户第二次实机启动刷的）、`51609236254`（`408b9ee`，第三次，屏幕照片定位到根因）、`51765958941` / `51768938251`（系统启动成功、界面起不来，见 9.2）、`51786136672`（GPU 版，确认 sway 在用 GPU）。

内核：`v168-rocknix-7.0.10@363552692`，`v168_defconfig`，`check_kernel_config` 全部满足（43 / 38 / 2 项）；
`Image` 18,884,616 B（Debian 线 18,212,872 B），模块 308 个（Debian 线 297 个）。重新打出来的 `SYSTEM` 1,936,248,832 B
（官方的 1,261,281,280 B 加上 5 个社区主题约 750 MB）。重新打出来的 `SYSTEM` 1,267,662,848 B。
冷编译 19 分钟（kernel job），ccache 命中后 kernel job 约 2 分钟；`rocknix` job 现在约 8 分钟（`SYSTEM` 变大后 `mksquashfs` 约 5 分钟）。

出包后做过的核对（只证明包的内容对，不证明能在机器上跑）：

- CI 里 `build-rootfs.sh` 的 33 项自检全部通过：squashfs 里有 `7.0.10+` 的模块目录且没有别的内核版本、有
  `devices/V168 (minimal)` quirk 目录、有 WMT 固件、`/etc/firmware` 软链还在、三个服务有启用链接、没有
  `.please_resize_me`；简体中文翻译、`zh_CN` locale 数据、中文字体、主题及其中文字体设置、PortMaster 安装包和
  启动脚本、box64 / box86 都在；`retroarch.cfg` 已是简体中文；触摸手柄覆盖层和它引用的 21 张图片都在，默认设置指向它，
  RetroArch 菜单是 materialui；5 个社区主题和主题清单都在，默认主题是 Alekfull-NX 且它的 720p 资源档排在第一；
  simg 头的总块数 × 4096 等于 ext4 镜像大小。
- 把首次全绿 run `51541214131` 的 artifact 下载回来解包（之后只改了 `SYSTEM` 的内容和内核配置，boot.img 的打包步骤没变）：`boot-rocknix-v168.img` 头部 `kernel_addr 0x40200000` / `ramdisk_addr 0x44000000` /
  `tags_addr 0x4e000000` / 页大小 2048 / cmdline `bootopt=64S3,32N2,32N2`；kernel 段与 `kernel.shim` 逐字节相同，
  ramdisk 段与 `initramfs.cpio.gz` 逐字节相同；shim 里追加的 DTB 与 `v168-rocknix.dtb` 相同。
- DTB：`model = "V168 (minimal)"`（和 quirk 目录名一致）；`/chosen/zimage64,cmdline-override` 是第 3 节那条；
  `/chosen/linux,initrd-start/end` = `0x44000000 .. 0x442c1e4a`，正好是 initramfs 的 2,891,338 字节。
- 编出来的内核 `.config`（首轮 run `51530694067` 的 artifact）：`SQUASHFS=y`、`SQUASHFS_ZSTD=y`、`OVERLAY_FS=y`、
  `EXFAT_FS=y`、`USB_HID=y`、`INPUT_UINPUT=y`、`NTFS3_FS=y`、`MODULE_COMPRESS` 未开、`CMDLINE_FORCE` 未开；
  之后加的 `FUSE_FS=y` 由 CI 里的 `check_kernel_config` 核对。

## 9. 已知限制与待验证

### 9.1 前两次实机启动黑屏：官方 initramfs 的 `OSNAME` 没有定义（已修）

2026-12-24 前两次实机启动（run `51562089350`、`51586186275` 的产物）：内核启动到 ROCKNIX 的 initramfs，按卷标找到并挂上了
linux 分区（`/dev/mmcblk1p24` / `/dev/mmcblk0p24`，盘号随 TF 卡有无变化，卷标 `rocknix`），之后黑屏、插电脑没有反应。

第三次启动（run `51609236254`，initramfs 带进度行）的照片给出了原因：

```
v168-initramfs: mount -o rw,noatime LABEL=rocknix -> /dev/bind_tmp（返回 0）
v168-initramfs: LABEL=rocknix 已挂到 /dev/bind_tmp，开始 bind _flash
v168-initramfs: mount -o bind /dev/bind_tmp/_flash -> /flash（返回 255）   ← 重复 15 次
Unable to find /dev/bind_tmp/_flash, powering off and on should correct it.
Power off in 3s... 2
```

`boot=FOLDER=…` / `disk=FOLDER=…` 模式下，官方 init 的 `mount_folder()` 要把分区里的 `${OSNAME}_flash`、`${OSNAME}_storage`
两个目录 bind 到 `/flash`、`/storage`，但 `init` 和 `functions` 里从头到尾没有给 `OSNAME` 赋值，于是它去找不存在的
`/dev/bind_tmp/_flash`，失败 15 次后调用 `poweroff` —— 所谓黑屏就是这轮关机（关机在这台机器上停在黑屏，不重启）。

修复（`rocknix/patch-initramfs.py`，kernel 不变）：在 init 开头定义 `OSNAME=rocknix`（镜像里的目录就是 `rocknix_flash`、
`rocknix_storage`）；mount 失败时的报错改为写进内核日志（官方 init 把它丢掉了）。

复查时发现同一处还有第二个问题（也一并修了）：`mount_folder()` 在 bind 完 `/flash` 之后执行
`mount -o remount,ro /flash`。`remount` 不带 `bind` 时改的是整个文件系统的只读标志 —— 官方这样写是假设 `boot=` 和 `disk=`
指向两个不同的分区；本机 `/flash` 和 `/storage` 在同一个分区上，之后 `/storage` 再以读写方式挂载同一个分区会得到
`EBUSY` 或只读（重试 15 次后同样会关机）。现在改成 `mount -o remount,bind,ro /flash`，只把 `/flash` 这一个挂载点设成只读；
挂完 `/storage` 后会往内核日志打一行 `/storage is writable` 或 `/storage is NOT writable`。
官方 init 里别的 `remount,ro /flash`（更新流程里的几处）没有动，更新功能在 V168 版里是停用的。

复查之后做了一次整体检查（`rocknix/check-variables.py`，每次构建都会跑）：官方 initramfs 里 `OSNAME` 是唯一一个真的
「用了但没赋值」的变量（其余几个来自它 source 的 `os-release`）；用户态启动路径上被列出的变量都是运行时从设置、`os-release`、
`profile.d` 或 source 进来的配置里来的，或者用之前先判断了是否为空，没有发现会影响本机启动的缺失。

这张照片还说明了两件事：控制台字体没有汉字，屏幕上的中文是乱码，所以打上屏幕的信息一律用英文；
这台机器两次启动的 linux 分区盘号不同（`mmcblk1p24`、`mmcblk0p24`），按卷标查找是必要的。

### 9.2 系统启动之后界面不出来：EmulationStation 拿不到 EGL 配置（已解决，主界面已在 GPU 上显示）

2026-12-25 修复 9.1 之后实机：内核、initramfs、systemd 都正常启动（屏幕上能看到各阶段的服务日志），之后黑屏但有背光；
按音量键会显示音量提示 —— 说明合成器 sway 在运行。回到 Android 从 `/cache/v168/boot.log` 取到系统日志：

```
sway: active    essway: activating (restart counter is at 151)    rocknix-autostart: active
start_es.sh: ERROR Error creating SDL window!
             Couldn't find matching EGL config (call to eglChooseConfig failed, reporting an error of EGL_SUCCESS)
             Renderer failed to initialize!   Window failed to initialize!
DRM devices: card0 card1 renderD128    panfrost: 13040000.gpu (bound)
```

也就是 EmulationStation 每次启动都创建不了 GLES 窗口。内核的 panfrost 驱动已经绑定，但到合成器这一层拿不到硬件的 EGL 配置
（sway 日志在这次启动里没有取到，很可能它也没能用上 GPU、退回了软件合成）。这台机器的 Mali-T720 在这版内核 + mesa 26.2 下
能不能用硬件渲染还没有结论。

中间做过一版让 EmulationStation 用 mesa 的软件渲染（`LIBGL_ALWAYS_SOFTWARE=1`，v168-ci `63888b0`），只是为了先让界面出来；
用户要求界面必须用 GPU 绘图，这一做法已经撤回（v168-ci `9cb8000`）。

#### GPU 版实测（2026-12-25，run `51786136672`）

界面固定用 GPU 的版本在真机上的 cache 日志：

```
sway: EGL driver name: panfrost
sway: Creating GLES2 renderer … Using OpenGL ES 2.0 Mesa 26.2.4 … GL renderer: Mali-T720 MC2 (Panfrost)
sway: connector DSI-1: Requesting modeset
panfrost 13040000.gpu: mali-t720 id 0x720 … clock rate = 449999634
start_es.sh: ERROR Error creating SDL window!  Couldn't find matching EGL config (…)   ← 每次启动都如此
```

内核的 panfrost 和 mesa 都在工作，合成器 sway 用的是 GPU。问题只在 EmulationStation 这一层：它向 EGL 要的配置找不到。
按 ROCKNIX 版 EmulationStation 的源码（`Renderer_GLES30.cpp` 的 `setupWindow`），它要的是：GLES 3.2 的上下文（建不成时退到
3.1、3.0）、红绿蓝各 8 位、**模板缓冲 8 位**、窗口表面、不要求深度缓冲；SDL 把这些转成 `eglChooseConfig` 的条件
（`EGL_RED/GREEN/BLUE_SIZE 8 + EGL_STENCIL_SIZE 8 + EGL_RENDERABLE_TYPE EGL_OPENGL_ES3_BIT_KHR + EGL_SURFACE_TYPE EGL_WINDOW_BIT`）。
是哪一项条件在这台机器上没有匹配的配置，上机之前判断不了。

#### 现在的做法（v168-ci `0a5ed6b`、`f10bc93`，run `51799125908`）

* `v168-eglprobe`（CI 交叉编译，源码 `rocknix/eglshim/v168-eglshim.c`）：`v168-egl-fix.service` 在 sway 起来后运行它。它连上 sway，
  列出 EGL 提供的全部配置，分别统计原条件和几种放宽条件（去掉模板缓冲、只要求 GLES2、……）各能找到多少个配置，
  再建一个 GLES 上下文并打印 `GL_RENDERER`。结果写进 `/run/v168-eglprobe.txt`，也进 cache 分区的 `boot.log`。
* `libv168-eglshim.so.1`：一个转发用的 EGL 库。SDL 支持用环境变量 `SDL_VIDEO_EGL_DRIVER` 指定加载哪个 EGL 库，垫片把 SDL 会取的
  21 个 EGL 函数原样转给真正的 `libEGL.so.1`；只有 `eglChooseConfig` 在原条件一个配置都找不到时，逐项放宽再找，并把是哪一项不满足
  写进内核日志。如果探测结果是「原条件找不到、放宽后能找到」，`v168-egl-fix` 就给 `essway.service` 加上这个设置。图形仍然由 GPU 画。
* 保留 `EGL_LOG_LEVEL=debug LIBGL_DEBUG=verbose`（EmulationStation 的 mesa / EGL 调试输出进系统日志）。

如果探测显示连放宽后的条件也找不到配置，或者 GLES 上下文建不起来，再根据探测结果处理。

#### 定案：这台机器的 EGL 配置不带 `EGL_OPENGL_ES3_BIT_KHR` 标记（2026-12-26）

探测程序在真机上跑通后的结果：sway 的 Wayland 显示上共有 **72 个 EGL 配置**，但 `eglGetConfigAttrib` 查到的
`renderable` 字段全是 `0xc`（`ES2 | OPENGL`）或 `0xd`（`ES1 | ES2 | OPENGL`），**没有任何一个带 `0x40`（`EGL_OPENGL_ES3_BIT_KHR`）**。
而 EmulationStation（GLES3 版）通过 SDL 请求的配置带 `EGL_RENDERABLE_TYPE = 0x40` 和 `EGL_STENCIL_SIZE = 8`，所以永远返回 0 个配置。
探测同时确认：只把请求里的渲染类型放宽为 `EGL_OPENGL_ES2_BIT`（0x4）就能找到 **8 个**配置（其中包含 RGB888 + 模板缓冲 8 位），
而上下文版本是在建上下文（`eglCreateContext` 的 client version）时决定的 —— sway 就是在这台机器上用 `Mali-T720 MC2 (Panfrost)` 渲染器正常工作的。

中间两次小插曲（都已修）：① `v168-egl-fix.sh` 的 grep 与探测程序输出的行格式不一致，导致明明探测成功却判成了“无法下结论”，修补库没启用；
② 探测程序里 `EGL_CONTEXT_MAJOR_VERSION_KHR` 常量值写错（写成了 `0x30D8`，正确是 `0x3098`），建上下文测试才全报 `EGL_BAD_ATTRIBUTE`。
现在修补库不再等探测脚本判断，而是由设备 quirk `001-device_config` 在每次开机第一次启动主界面之前就写进 `essway.service` 的
`/run` 附加设置（`SDL_VIDEO_EGL_DRIVER=/usr/lib/libv168-eglshim.so.1`），主界面从一开始就用修补库选配置。
探测服务仍会在开机后运行一次，把结果写进 cache 日志供核对。

#### 修补库生效之后：GLES 3.x 上下文报 `EGL_BAD_CONFIG`（改用 `MESA_GLES_VERSION_OVERRIDE=3.1`）

run `51914366674` 上机后：修补库正常生效（日志里 `eglChooseConfig` 放宽为 `EGL_OPENGL_ES2_BIT` 找到了 8 个配置），但主界面接着在建上下文时
失败退出（exit code 134，`abort`）：

```
Unable to create OPENGL ES 3.0 context: Could not create EGL context (call to eglCreateContext failed, reporting an error of EGL_BAD_CONFIG)
```

也就是说这台机器上，配置表里不带 `0x40` 不只是个标记问题 —— 用这些配置去建 GLES 3.0 / 3.1 / 3.2 上下文都会被拒（探测程序实测三个版本全报
`0x3005` `EGL_BAD_CONFIG`，只有 GLES 2.0 上下文能建成，渲染器是 `Mali-T720 MC2 (Panfrost)`）。

查 Mesa 源码找到版本是怎么算的（`st_manager.c` 的 `get_version` → `version.c` 的 `compute_version_es2` → `driutil.c` 的 `api_mask`）：
`compute_version_es2` 要求一串必需的扩展/上限都满足才算出 GLES 3.0；panfrost 在 T720 上虽然 `essl_feature_level` 是 310（编译器支持 ESSL 3.1），
但版本计算里有一项没满足，算出来 `max_gl_es2_version` 只有 20，于是 `driutil.c` 不给 `api_mask` 加 `__DRI_API_GLES3`，配置表上也就不会标 `0x40`，
并且 `driutil.c` 在 `eglCreateContext` 时按 `max_version` 拒绝创建 3.x 上下文。

解决（v168-ci `b6f1f83`）：用 Mesa 官方的版本覆盖变量 `MESA_GLES_VERSION_OVERRIDE=3.1` 写进 `essway.service` 的环境
（`001-device_config` 写到 `/run/systemd/system/essway.service.d/`）。它同时作用于：① 驱动上报的 `max_gl_es2_version`（变成 31，配置表因此带上
`0x40`，`eglChooseConfig` 的原条件也能直接找到配置）；② 建出来的上下文的 `ctx->Version`（`context.c` 建上下文时调 `_mesa_override_gl_version`，
变成 3.1，`GL_VERSION` 为 `OpenGL ES 3.1 …`）；而 GLSL ES 版本取 `essl_feature_level`（310，即 GLSL ES 3.10）。版本阶梯 3.2 不行会自动退到 3.1，
正好落在覆盖出的 3.1 上。修补库继续保留作为保底。图形全程仍是 panfrost 在 GPU 上渲染。

**实机验证通过（2026-12-26，run `51922003546` 的产物）**：用户确认界面显示出来了。cache 日志里 `essway: active`，探测结果是
`EXACT: 8`、`GLES context 3.1 created; GL_RENDERER: Mali-T720 MC2 (Panfrost); GL_VERSION: OpenGL ES 3.1 Mesa 26.2.4`。
也就是说 GPU 渲染这条路完全打通了。

#### 界面出来之后的两个尾巴：横屏与 USB 角色（v168-ci `2701721`，run `51928507544`）

* **横屏**：`111-sway-init` 里写死了 `rot=$(cat /sys/class/graphics/fbcon/rotate)`，而本机内核没有 `/sys/class/graphics/fbcon/rotate`
  这个文件，`rot` 为空、落到 `angle="0"`，往 `/storage/.config/sway/config` 追加了 `output DSI-1 transform 0`。修复放在
  `/usr/config/autostart/v168-rotation`：核对官方 `autostart` 脚本的执行顺序是「平台 quirk → 设备 quirk → `common`（含 `111-sway-init`）
  → `/storage/.config/autostart`（含 `/usr/config/autostart` 拷过来的脚本）→ `systemctl start ${UI_SERVICE}`」，所以 `/usr/config/autostart/`
  的脚本正好在 `111-sway-init` 之后、sway 启动之前执行。它删掉 sway 配置里已有的 `output DSI-1 transform` 行，写入按 `v168.rotate`
  （默认 1 = 90°）算出的角度，并加 `input type:touch map_to_output DSI-1`。
* **USB 没有设备**：日志显示 `cdc`（`rndis.usb0`、`idProduct=0x0106`）确实绑在 `musb-hdrc.3.auto` 上，但 UDC `state: not attached`，
  开机阶段内核跑了好几轮 `V168-OTG host work`（`host mode not latched yet`），之后没有 `device session` 记录 —— 控制器角色停在了 host，
  USB 链路没进设备模式。内核 `drivers/usb/musb/mediatek.c` 注册了带 `allow_userspace_control` 的 `usb_role_switch`，因此不用改内核：
  `v168-usb-network` 先解绑 UDC，把 `/sys/class/usb_role/*/role` 写成 `none` 再写 `device`，再绑 RNDIS，并起一个后台看护每 5 秒检查
  （角色不是 device 就切回 device，UDC 被解绑就重绑）。role 值也会写进 cache 日志。


#### 第一次带探测的实机结果（run `51799125908`）与修正（run `51909021629`）

第一次带探测的版本上机后，探测没有运行：`v168-egl-fix` 在 `/run/user/0`、`/run/user/1000` 找 `wayland-1` socket，而 ROCKNIX 的
`/etc/profile.d/04-sway.conf` 把 `XDG_RUNTIME_DIR` 设成了 `/var/run/0-runtime-dir`。因此垫片也没有启用，主界面照旧报找不到 EGL 配置。
修正版里探测脚本自动搜索 `/run/0-runtime-dir` 等位置，同时把 `essway.service` 的视频后端明确设为 `wayland`（`SDL_VIDEODRIVER=wayland`），
并把 unit 文件、sway 环境变量和 `swaymsg get_outputs` 一并写进 cache 日志。垫片还加了一条保底条件（只要 RGB888 + GLES2）。

#### USB 网络：ROCKNIX 默认是 NCM 而不是 RNDIS（改为 RNDIS）

> **2026-12-29 更新**：USB 网络（RNDIS）、USB 串口和 `v168-usb-role-guard` 已全部移除，本小节及后面关于 RNDIS/串口/role-guard 的记录只作历史参考；当前 USB 方案（OTG 自动 host + 手动 OTG 5V 确认）见第 11.11 节。

ROCKNIX 的 `usbgadget network` 在 `cdc` gadget 里建的是 `ncm.usb0`（CDC-NCM），并写微软兼容 ID `WINNCM`；`idVendor:idProduct` 是
`1d6b:0104`，产品名取自 `QUIRK_DEVICE` 或设备树 `model`（本机是 `V168 (minimal)`）。Windows 在“其他设备”里看到的 `V168 (minimal)` 就是这个
NCM 接口；NCM 接口不能绑 RNDIS 驱动，所以在 Windows 里手动指定 RNDIS 驱动无效（Windows 10 对 NCM 支持也差）。

第一次改 RNDIS 的版本上机后，电脑上只出现了一个串口、没有网络设备：启动早期在 initramfs 里建的串口 gadget（`v168ser`）没有被拆掉，
还占着 UDC（它带的 shell 也还开着 `/dev/ttyGS0`）。原来拆它的代码放在 `switch_root` 前面一行，但官方 init 在那之前就执行了
`mount --move` 把 `/dev`、`/sys` 搬走，所以那段代码里的 `/sys/kernel/config/...` 和 `/dev/kmsg` 都不存在了，什么也没执行；而且
`rm -rf` 也删不掉 configfs 的目录结构。现在拆串口的代码挪到了 `mount --move /dev` 之前，按“先解绑 UDC、删 `configs` 里的符号链接、
再按顺序 `rmdir` 子目录”的方式清理；系统里的 `v168-usb-network` 也会先结束所有打开 `/dev/ttyGS*` 的进程、清掉非 `cdc` 的 gadget 目录，
再启动 `usbgadget network` 并转成 RNDIS。cache 日志会打出每个 gadget 绑定的 UDC、功能和 `idProduct`。

NCM 转 RNDIS 的第二版（`0x0105`）上机后，串口 `v168ser` 确实消失了，`cdc`（里面已是 `rndis.usb0`）也绑在 UDC 上且 `state=configured`，
但 Windows 里仍然没有网络适配器，只有一个**根本打不开**的串口。查内核源码（`drivers/usb/gadget/composite.c` 与 `configfs.c`）找到了真正原因：

- 内核向 Windows 发送微软 OS 描述符的条件是 `cdev->use_os_string && cdev->os_desc_config` 同时成立。前者来自 `os_desc/use=1`，
  而 `os_desc_config` 只有往 **`os_desc/` 目录里建一个指向 `configs/c.1` 的符号链接**（触发 `os_desc_link`）才会设置。
- ROCKNIX 的 `usbgadget`（以及我们原地 NCM 转 RNDIS 的脚本）只写了 `os_desc/use=1`，**没有做 `os_desc/` 软链**。
- 结果 Windows 收不到微软兼容 ID `RNDIS`，而 RNDIS 的控制接口恰好是 `class 2 / subclass 2（ACM 子类）`，于是 Windows 给它装上了串口驱动
  `usbser` —— 生出一个 COM 口，但它后面跑的其实是 RNDIS，不是串口协议，所以根本打不开，也成不了网络适配器。`0x0105` 也被缓存成了坏串口。

修正（v168-ci `b6f1f83`）：`v168-usb-network` 不再在 `usbgadget` 建好的目录上改，而是先解绑所有 gadget、停掉握着 `/dev/ttyGS*` 的进程、
按 configfs 顺序彻底删光所有旧 gadget，再**从零建一个干净的 RNDIS gadget**：`idProduct=0x0106`（全新、没被 Windows 缓存过的 ID）、
标准复合 IAD 设备类 `bDeviceClass=0xEF / bDeviceSubClass=0x04 / bDeviceProtocol=0x01`、`compatible_id=RNDIS` / `sub_compatible_id=5162001`，
并且显式建 `ln -s "$G/configs/c.1" "$G/os_desc/c.1"` 和 `os_desc/use=1`，然后绑 UDC、配 `169.254.170.2` 和 DHCP（给电脑分 `169.254.170.1`）。
Windows 10/11 拿到微软兼容 ID 后会用自带的 Remote NDIS Compatible Device 驱动。这一版还没有上过真机。

同一次日志里的其它情况：

* `v168-growfs.service` 失败（扩容没做成，`/storage` 只有镜像那么大）。同一个分区还被只读地挂成 `/flash`，`resize2fs` 可能因此拒绝；
  现在扩容期间临时把 `/flash` 这个挂载点改成读写，并把它的输出记进 cache 日志。
* 电脑上没有任何 USB 设备。启动早期的 USB 串口 gadget 占着 UDC，系统里的 USB 网络可能因此绑不上；现在 initramfs 在
  交给 systemd 之前把它拆掉，并在 common 脚本之后再把 USB 模式设成 network（`/usr/config/autostart/v168-usb-network`）。
* `iwd.service` 失败：无线由 NetworkManager 管，不影响。
* `rocknix-report-stats.service` 失败：联网上报统计，不影响。
* 内核日志里 `ncp1854 … chip lost its configuration (CTRL2=0x6), re-initialising / charging disabled / charging enabled`
  每两秒出现一次：充电芯片驱动在反复重新初始化。原因还没有查（Debian 线上没有见过这个现象的记录），要确认它不影响充电。

### 9.3 Wi-Fi、蓝牙与 USB「先网络后串口」（2026-12-26 晚，run `51935867088`）

横屏和 GPU 界面确认可用之后，用户报告了三个剩余问题，逐一对应如下：

1. **点 Wi-Fi 菜单像“崩溃”**：日志显示不是主界面程序崩溃，而是 ROCKNIX 的 NetworkManager 走 `iwd` 后端，`iwd` 启动时检查内核加密算法发现缺 14 项
   （`CRYPTO_USER_API_HASH`、`CRYPTO_USER_API_SKCIPHER`、`KEY_DH_OPERATIONS`、`CRYPTO_ECB`、`CRYPTO_MD5`、`CRYPTO_CBC`、`CRYPTO_SHA256`、
   `CRYPTO_AES`、`CRYPTO_DES`、`CRYPTO_CMAC`、`CRYPTO_HMAC`、`CRYPTO_SHA512`、`CRYPTO_SHA1`）直接退出，D-Bus 激活 `iwd` 等 25 秒超时，
   界面看着就像卡死了。已在 **ROCKNIX 专用内核分支 `v168-rocknix-7.0.10`**（内核提交 `0997cb5d8`，用户允许改这个专用分支，共用分支不动）的 defconfig
   里把这 14 项全部设为 `=y`。
2. **蓝牙连不上设备**：V168 的蓝牙不是 USB 适配器（`BT_HCIBTUSB` 用不上），而是 MTK CONNSYS 里由 `mtk_stp_bt_soc.ko` 注册的**核内 HCI 设备（`hci0`）**；
   它在 `HCIDEVUP`（`hdev->open()`）时才通过 WMT 给射频上电，并且必须在 WMT 固件补丁握手完成之后进行（Debian 线靠 `v168-bt-up.sh` + `btup`）。
   新增 `v168-bt.service`（`After=v168-wmt.service`，oneshot）+ `v168-bt-up.sh` + CI 交叉编译的 `v168-btup`：加载 `ecc ecdh_generic bluetooth mtk_stp_bt_soc`、
   等 `hci0`、重试 `HCIDEVUP`、拉起 BlueZ；状态和日志写进 cache 分区的 `boot.log`。
3. **USB 必须“先网络、后串口”**：用户补充的平台经验 —— 需要 USB 串口和网络同时用时，必须先伪装成网络、后伪装串口。之前只有 RNDIS（或串口排在最前）时，
   Windows 会把整组设备当成串口（`usbser`），看不到网络适配器。
   `v168-usb-network` 现在从零建一个**复合 gadget**：在同一个 `configs/c.1` 里先 `ln -s` `rndis.usb0`（接口 0/1）、后 `ln -s` `acm.gs0`（符号链接创建顺序
   决定配置描述符中的接口顺序）。参数：`idVendor=0x1d6b`、`idProduct=0x0107`（全新 ID 避开 Windows 旧驱动缓存）、`bDeviceClass=0xEF/0x04/0x01`、
   微软 OS 描述符完整（`os_desc/c.1` 软链 + `RNDIS`/`5162001` 兼容 ID）。后面那个 ACM 串口由 `v168-serial-getty.service` 提供一个 root 终端（打开电脑上的 COM 口即可输入命令）。
   角色仍强制为 `device`（经 `none` → `device`），保留每 5 秒检查角色与 UDC 绑定的看护。手机网络 IP 仍为 `169.254.170.2`（DHCP 给电脑分 `169.254.170.1`）。
   **血的教训：绝不在用户态脚本里 `rmdir` configfs 的串口函数目录**（`rmdir` 走 `gserial_free_port` → `wait_event(port->close_wait, gs_closed(port))`，
   不可中断 `D` 状态等待；只要还有一个进程开着 `/dev/ttyGS0`，目录删除就永远睡眠并握着 configfs 锁，把后续 `ls` 和 `rocknix-autostart.service` 全部卡死）。
   清理只需“解绑 UDC + 删除 `os_desc/` 和 `configs/` 里的符号链接”，旧目录留在原地完全无害。串口终端服务 `v168-serial-getty.service` 必须
   `After=rocknix-autostart.service`（不能在 autostart 的 USB 脚本运行之前去开串口）。
   再补两条同类教训（2026-12-26 深夜）：① **不要在某个服务里用 `systemctl start B` 同步启动一个 `After=本服务` 的服务** —— systemd 会三方互等死锁
   （这次 USB 已经全部建好，就死在这一句）。所有 USB 建网卡改到独立服务 `v168-usb-setup.service`（autostart 只用 `--no-block` 触发或直接随
   `multi-user.target` 启动），脚本里所有 `systemctl`/`nmcli` 都加 `timeout` 或 `--no-block`。② **蓝牙收包回调为 NULL**：`mtk_stp_bt_soc.ko`
   必须在 `do_common_drv_init`（里面调 `stp_drv_init` 注册 `mtk_wcn_stp_if_rx_f` 回调）之后再首次加载；提前 `modprobe` 会让它调空 wrapper 回调，
   收包指针 `stp_if_rx` 永远为 NULL，芯片回了 HCI 数据也被丢掉（日志表现 `mtk_wcn_sys_if_rx is NULL`、`Opcode 0x0c03 failed: -110`）。
   解决办法：`v168-wmt-up.sh` 不加载它，由 `v168-bt-up.sh` 等到 dmesg 出现 `do_common_drv_init:finish common driver init` 后再加载
   （不能用 `rmmod` 补救，因为该驱动 `BT_exit` 没有注销 `hci0`）。

### 9.4 其它待验证项

（历史记录）2026-12-24 第一次实机启动（刷的是 run `51562089350` 的产物）：内核启动到 ROCKNIX 的 initramfs，
按卷标找到并挂上了 linux 分区（`/dev/mmcblk1p24`，卷标 `rocknix`，文件系统干净），之后屏幕变黑，插电脑没有反应。
之后停在哪一步还不清楚（ROCKNIX 默认不配置 USB gadget，所以「电脑没反应」不能说明系统没起来）；
用第 6.1 节的调试版 boot.img 取启动日志再定位。

1. **GPU**：Mali-T720 走 panfrost + mesa 在 V168 上没有验证过（Debian 线只验证过显示）。设备树里 GPU 节点没有 OPP 表，
   panfrost 不会注册 devfreq。sway 和 EmulationStation 需要 GLES；如果 GPU 起不来，界面出不来。
2. **音频**：ALSA 声卡 `mt6735mt6328` 在 V168 上没有验证过，ROCKNIX 默认走 pipewire。
3. **休眠 / 电源键**：没有做 suspend，第一次开机把 suspend 模式设成 `off`；ROCKNIX 的 logind 默认
   `HandlePowerKey=suspend`，改完之后按电源键不会休眠，是否弹出 ROCKNIX 的电源菜单要看 `rocknix-hotkey` 的行为。
   长按电源键的硬件复位不受影响。
4. **旋转方向**：`fbcon=rotate:1` 是猜的方向；如果界面上下颠倒，在 `system.cfg` 里加 `v168.rotate=3`。
5. **输入**：界面和 RetroArch 的游戏可以只用触摸（第 5.4 节：EmulationStation 把触摸当点击，游戏里有虚拟手柄），
   独立模拟器和 PortMaster 端口仍然需要 USB（OTG 转 host）或蓝牙手柄。触摸驱动只在 Debian 线上见过注册日志，
   坐标、虚拟手柄在 5 英寸多屏幕上的手感、RetroArch 菜单能否点按都还没有验证；蓝牙也没有验证过。
6. **Wi-Fi 出现的时间**：`wlan0` 要等 `v168-wmt` / `v168-wifi` 两个服务跑完才出现（十几秒到半分钟）；
   ROCKNIX 用 NetworkManager，默认 `wifi.enabled=1`，应能自动接管，但开机时 `wifictl enable` 可能早于 `wlan0` 出现。
7. **温度传感器**：quirk 里指向 `thermal_zone0`，没有核对过它是不是 SoC 温度。
8. **中文**：EmulationStation 的翻译约 84%，没译到的条目显示英文；RetroArch 菜单字体换成 Noto CJK 后的实际显示、
   屏幕键盘能否输入中文、社区主题里用回退字体显示的中文长什么样，都没有在真机上看过。
9. 在线更新、`installtointernal`、ABL 更新都被停用；要升级只能用新的官方包重新出包。
10. **Port 游戏**：没有实际装过端口。端口要从 GitHub 下载；GPU（panfrost）起不来的话大部分端口也跑不了。
11. `automount` 的 eMMC 跳过靠补丁脚本；ROCKNIX 自己的判断是「有 `mmcblk0boot0` 就当 Android 设备」，
    两个条件只要有一个成立就不会挂错。

## 10. 下一步

1. 上真机：`fastboot boot boot-rocknix-v168.img` + 刷 simg，看屏幕上的内核日志能不能走到 ROCKNIX 的启动画面和 sway；
   进不去时先看停在哪个阶段（内核日志 → `rocknix-splash` → systemd → sway）。
2. 进系统后逐项核对第 9 节：`glxinfo`/`es2_info` 看 panfrost，`aplay -l` 看声卡，`ip a` 看 `wlan0`，接手柄看 `/dev/input`。
   界面应是中文：看 EmulationStation、主题、RetroArch 菜单里的中文是否都正常显示；进 PortMaster 装一个 aarch64 端口试跑。
2b. 上面的修复只解决了「initramfs 关机」这一步；之后 systemd、界面、GPU 能不能起来还没有在任何一次启动中验证过，
   下一次启动如果仍进不了界面，用第 6.0 节的通道（屏幕上的进度行、cache 分区里的 `/cache/v168/boot.log`）取日志。
3. 只用手指操作一遍：点选、返回、拖动列表、屏幕键盘打字；进一个 RetroArch 游戏看虚拟手柄的位置和菜单键。
4. 确认可用后：在 Debian 线的 `docs/0-progress.md` 记录结果，把设备 quirk 的几个猜测值（旋转方向、温度 zone）改对。


## 11. 2026-12-27 Switch 原生底栏与合集展开首页、元数据抓取源与充电修复

### 11.1 定制 EmulationStation 二进制与内置方式

- 源码：`ROCKNIX/emulationstation-next` commit `dbeda55f43e124463ee61246563dfdfa67a87423`（与设备原二进制同一版本）。
- 编译环境：GitHub `ubuntu-24.04-arm`（原生 ARM64，glibc 2.39 ≤ 本机 2.44），`DEVICE=H700`，CMake 参数与官方一致（`ROCKNIX=1`、`DISABLE_KODI=1`、`ENABLE_FILEMANAGER=0`、`CEC=0`、`ENABLE_PULSE=1`、`GLES3=1`，仅 `USE_SYSTEM_PUGIXML=0` 改为静态链接 pugixml 子模块，不依赖手机没有的系统 pugixml .so）；`strip --strip-unneeded`。
- 预编译文件位置：`rocknix/prebuilt/emulationstation`（**10,494,064 B**，sha256 `e2c894c50e1b36569ab51430aca0b3b646f55d76ddff00ebefd048d286d66190`（当前最新 Switch UI 重构版：2026-12-30 大封面首页 + 封面网格列表 + 宽松菜单，run `52670833481`，sha256 `9fadd517…233` 见 11.16；前一手柄检测/OTG 版为 `e2c894c5…` / `565ee05c…14b70`）；此前含「咪咕手柄」绑定页、咪咕回连软休眠唤醒与 USB OTG 模式页；以仓库 `rocknix/prebuilt/emulationstation` 为准））；`build-rootfs.sh` 在叠完 overlay 后安装到 `$SYS/usr/bin/emulationstation` 并做强 SHA256 断言，CI 另对主题图标、头像、USB OTG 模式服务启用链接做自检。ES 补丁在 **`es-custom` 分支**（2026-12-29 起已推送保留在远端）的 `es-custom/systemview.patch`（推该分支触发 `build-es-custom`，产物 `es-custom-bin` 里的 `emulationstation` 拷回 `rocknix/prebuilt/emulationstation` 并更新 `PATCHED_ES_SHA256`）；当前最新构建 run `52569432649`（`es-custom` 提交 `7b3d154`；前一版含手柄检测页为 run `52483115098` / 提交 `42c57fe`）。
- 功能与交互（均已真机截图验证）：
  - 底栏 7 圆图标：爱心收藏、Wi-Fi、手柄蓝牙、搜索、工具（`tools` 列表）、设置、电源；方向下进入、左右切高亮、A 执行、上/B 返回，另支持鼠标/触屏点击；首页隐藏原生 `helpsystem` 行提示，不与标签重叠。
  - 中间行直接摆游戏（不再摆 PICO-8/Splore 占位、Music Player、Ports、Tools 机种卡）；星露谷封面取 `ports/gamelist.xml` 的 `<image>`/`<thumbnail>`（已登记 `./stardewvalley1615/cover.png`），缺封面回退默认手柄图标，0 字节图片自动跳过；非收藏游戏合集 ≤5 全显示、>5 显示前 4 个 + 带合集图标的“更多”（按名字排序、两行标签显示游戏名与 `（合集名）`），点游戏启动、点更多进合集；收藏夹不占首页卡位，爱心进 `favorites`。
  - 2026-12-29 新增「设置 → USB OTG 模式」页（`GuiV168Otg.h/.cpp`，主菜单在「系统设置」后加一行）：全屏深色设置页，一个「手动 OTG 模式」开关 + 当前状态行；手动开启时弹 Switch 风格确认弹窗（深色圆角面板 + 取消/开启两个胶囊按钮，默认焦点在「取消」，A/触摸确认、B/点面板外取消）告知会输出 5V；关闭与自动识别 OTG 设备不弹窗。详见 11.11。
  - 临时主题测试时通过 SSH 将已验证二进制 `mount --bind` 到 `/usr/bin/emulationstation`（原版备份在 `/storage/.cache/emulationstation.stock`）；刷入下列 rootfs 即永久固化。

### 11.2 充电守护与元数据抓取器默认

- ~~`v168-usb-role-guard.service`（`v168-usb-role-guard.sh`）每 3 秒确保 `/sys/class/usb_role/*/role` 为 `device`~~：**2026-12-29 已删除**。USB 角色改由内核 `usb-conn-gpio` 的 ID 中断事件驱动（默认 device、插入 OTG 适配器自动 host、拔出回 device），手动 OTG 模式由 `v168-usb-mode.service` 写内核 `force_role=host` 强制 host 并输出 5V；详见 11.11。
- 抓取器默认：`Scraper=ScreenScraper`、`ScraperRegion=""`（AUTO 走中文/国行匹配）、`DisabledManualScrapers=TheGamesDB;HfsDB;IGDB;ArcadeDB`、`ScrapeVideos=false`、`ScrapeManual=false`。

### 11.3 CI 产物（run `52006573883`，v168-ci 提交 `92fb39e`，全绿）

- 工作流：`rocknix` run `52006573883` **completed/success**，自检全部 OK。
- 产物 artifact：`v168-rocknix`（ID `17935572804`，下载地址 `https://github.com/kesry-mobile/v168-ci/actions/runs/52006573883/artifacts/17935572804`，含 `SHA256SUMS` 与打包日志）。
- 文件精确大小与 sha256（取自 CI 自检后打印的输出）：
  - `boot-rocknix-v168.img`：10,936,320 B，sha256 `f1e2751735dd99c8442626ca28f26cc34f3351f861ec8727020179d4fb95dc0f`
  - `v168-rocknix-rootfs.simg`：2,250,614,768 B，sha256 `8275c16aa911d5f57b2b0891be17c8267e580a04075dcdbea9a607ec6ee0ad8d`
  - `SYSTEM`（squashfs）：2,230,923,264 B，sha256 `0d7ef061ee222f363186dc4d0c2b39227343c33978415f1d19eb32db415d8bf7`
- 刷写（只更新 rootfs 即含定制 ES 与全部默认配置；boot 内核 `0997cb5d8` 未变可沿用，也可一起刷）：`fastboot flash linux v168-rocknix-rootfs.simg`，如需同刷引导再 `fastboot flash boot boot-rocknix-v168.img`。刷 `linux` 分区不会清除 `/storage` 用户数据与已存设置。


### 11.4 2026-12-27 触屏点击修复与返回键行为

- **问题**：底栏图标用触摸点没反应（手柄/键盘正常）。根因是自定义首页的 `SystemView::hitTest` 直接返回 true 却没有把 `SystemView` 加进命中列表，`Window::processMouseButton` 拿不到 `onMouseClick` 的调用对象；键盘走 `input()` 所以不受影响。
- **修复**：`hitTest` 在 `mSwitchHome` 时 `pResult->push_back(this)`；并在底栏未聚焦时吞掉 `BUTTON_BACK`（首页按返回不再弹「跳转至制造商」侧栏）。新二进制 sha256 `2fb8ea7c976bbd51e9e91fb1d48cb463a99c536a00bcadb64f32b1bc32b24291`。
- **真机验证**（uinput 虚拟触摸屏，abs 范围与真实 Goodix 一致 0..719×0..1279，走 Sway wl_touch → SDL 触摸→鼠标合成，与手指同一链路）：点 Wi-Fi/工具图标打开对应窗口、点游戏卡片真正启动游戏、点「更多」进入合集列表、首页按 B 无反应。
- **CI 产物（run `52061368516`，v168-ci 提交 `8afce0b`，全绿）**：artifact `v168-rocknix`（ID `17957515747`）；`boot-rocknix-v168.img` 10,936,320 B sha256 `5eb97dfd5d0fc53beee630925ac196824ae4b4a8f03997c55151f27d24fea11f`；`v168-rocknix-rootfs.simg` 2,250,618,864 B sha256 `b5142e47fc9a5afb2bb0c391c14e9ee5e107507d188c90b8e80c82182e3e6197`。


### 11.5 2026-12-27 摇杆操作与选中样式调整

- **摇杆**：自定义首页与底栏的方向判断由 `isMappedTo("left"/"right"/"up"/"down")` 改为 `isMappedLike(...)`，左/右摇杆（`leftanalog*` / `rightanalog*`）与十字键都能操作（与设置菜单一致）。真机用 uinput 虚拟手柄（id 与 `es_input.cfg` 的 Xbox 360 条目 GUID `030000005e0400008e02000010010000` 一致）验证：摇杆下→进底栏、右→切 Wi-Fi、上→回卡片排。
- **选中样式**：底栏选中不再把圆底反白/图标变深（底色保持 `0x3B3F47`、图标原色），只用青色高亮圈标识；卡片选中不再提亮底色（保持 `0x2A2D34`），只留青色边框。
- **CI 产物（run `52065894584`，v168-ci 提交 `064fa31`，全绿）**：artifact `v168-rocknix`（ID `17959400487`）；`boot-rocknix-v168.img` 10,936,320 B sha256 `68487104639f9c592f26073808f78bc6d32453a2aea0f6088e859894867c87c4`；`v168-rocknix-rootfs.simg` 2,250,614,768 B sha256 `9a7ae8576c67a277491628d9c5197154d6eba894da289b955d50d1db1c9501c4`。


### 11.6 2026-12-27 手柄入口、搜索与合集

- **手柄入口**：底栏「手柄」图标由 `GuiBluetoothDevices`（蓝牙设备列表）改为 `GuiControllersSettings::openControllersSettings(mWindow)`（手柄和蓝牙设置：启用蓝牙开关、自动/手动配对、蓝牙设备列表、玩家分配）。
- **搜索**：`showQuickSearch()` 依赖 `SystemData::getSystem("all")`，需要 `CollectionSystemsAuto` 含 `all`；本机无实体键盘需要 `UseOSK=true` 才会弹出屏幕键盘。默认值已写进 `build-rootfs.sh` 的 es_settings.cfg；首页展开合集时跳过 `all` 避免游戏重复。验证：底栏搜索 → 屏幕键盘 → 输入 → 过滤后的「所有游戏」列表。
- **CI 产物（run `52075255228`，v168-ci 提交 `2c59dce`，全绿）**：artifact `v168-rocknix`（ID `17962512955`）；`boot-rocknix-v168.img` 10,936,320 B sha256 `9747a702354ee89a8405b3eaa937d6062ef22631d99502a943a79313c87e862d`；`v168-rocknix-rootfs.simg` 2,250,618,864 B sha256 `1e03ac05caebe334c4456216959a85ee7cff36587086c286e251ea99b40749b6`。


### 11.7 2026-12-27 整段拼音搜索与导航音效

- **整段拼音搜索**：ES 原 `containsIgnoreCasePinyin` 用的 `es-core/src/utils/han.h` 只存拼音首字母；新增 `usr/share/emulationstation/pinyin.txt`（整段拼音表，44,355 字，由 pinyin-data kMandarin 去声调生成）并改 `containsIgnoreCasePinyin`，支持 xinglu / xinglugu / xlgyw 等子串匹配。真机验证 `xinglu` → 星露谷物语。
- **导航音效**：`EnableSounds=true` 默认开启；首页/底栏导航（键盘、摇杆、触屏）调用 `Sound::get(主题 _inc/sounds/clique/{move,select}.wav)->play()`。
- **CI 产物（run `52081069734`，v168-ci 提交 `677bae8`，全绿）**：artifact `v168-rocknix`（ID `17965635704`）；`boot-rocknix-v168.img` 10,936,320 B sha256 `08e40d22c80b9260d722fc80735b5d929d64bfde49a6cdd2f785a1e9be567125`；`v168-rocknix-rootfs.simg` 2,250,766,320 B sha256 `05721ca2f2b67eaea4093acd25fe40395c3df585118c0b4b3d31c3f2c56b4a70`。


### 11.8 2026-12-27 亮度滑条回读修复、Switch 电源菜单、软休眠与蓝牙回连唤醒

- **亮度滑条显示 5%**：`FileSystemUtil::skipUtf8Bom` 在不足 3 字节的 sysfs 文件（如背光值 1~9 的 `"8\n"`）上 `read(bom,3)` 触发 failbit 导致 `seekg(0)` 失败、`readAllText` 返回空。修复 `file.clear()` 后 `seekg(0)`。真机验证 54% → 59% → 退出重开 62% 正常回读。
- **Switch 风格电源菜单**：首页自绘 4 大圆图标面板（重启桌面 / 重启 / 休眠 / 关机），默认光标在休眠，选中仅青圈高亮，A/触摸确认（重启桌面/重启/关机二次确认），B/点外部关闭；触摸先 `cancelScreenSaver` 避免屏保黑屏遮挡菜单。
- **软休眠与回连唤醒**：休眠仅将背光写 0（不用 `rocknix-fake-suspend`，其会抓按键且本机白名单不含 `mtk-pmic-keys`）；任意键/触摸立即恢复亮度。同时后台临时脚本监测 `/proc/bus/input/devices` 中 `uhid`（蓝牙 HID）设备数最小值增长，蓝牙手柄回连约 0.75~1.6 秒自动唤醒亮屏。用 `/dev/uhid` 创建真实蓝牙 HID 设备实测验证。
- **CI 产物（run `52101316693`，v168-ci 提交 `0d20283`，全绿）**：artifact `v168-rocknix`（ID `17973167438`）；`boot-rocknix-v168.img` 10,936,320 B sha256 `d1a3edace796200a7380ba5f0e09964f90728daea852114217385029364f6b7b`；`v168-rocknix-rootfs.simg` 2,250,782,704 B sha256 `c3753214a2239988547630264b9a588072288b0152ee01d55a99dc5d5fc8d66b`。


### 11.9 2026-12-27 Switch 设置菜单风格与左右边界修正、无框电源菜单

- **Switch 菜单配色与全屏**：`common.xml` `<view name="menu">` 改为深灰 `1B1E24FF`、文字 `F2F3F5FF`、分组/选中字 `00E5CCFF`、选中底 `00E5CC38`（柔青半透明，非纯亮青）、分隔线 `2B2D35FF`；默认 `FullScreenMenu=true`（写入 `build-rootfs.sh` 与真机 `es_settings.cfg`）。
- **全屏菜单边距与底部间距**：`MenuComponent::onSizeChanged` 在全屏分支让 `mBackground` 铺满全屏（去掉原 `-32` 内缩造成的左右黑边），`mGrid` 左右各留 `3%` 边距、第 3 行（按钮区）高度额外加 `10px`（列表与「返回」不重叠）；非全屏分支保持原样。
- **无框电源菜单**：电源菜单不再画灰色矩形面板，改为全屏半透明遮罩 + 4 个 `0x585A62` 圆图标 + 青圈高亮与青色标签文字。
- **CI 产物（run `52107340781`，v168-ci 提交 `8fb2160`，全绿）**：artifact `v168-rocknix`（ID `17976240577`）；`boot-rocknix-v168.img` 10,936,320 B sha256 `dc303048a5bfebd33904dc24249d3814e5127f614f50548d5c9876b267588c72`；`v168-rocknix-rootfs.simg` 2,250,782,704 B sha256 `eab79fe0ff304693ce8fb4022448440407279395fe74e999888b480f96ddd5bc`。


### 11.10 2026-12-27 自动息屏软休眠化、CPU/Wi-Fi 低功耗与收藏崩溃修复

- **自动息屏 = 手动软休眠**：`SystemView::onScreenSaverActivate()` 在 Switch 首页直接调用 `v168SoftSleepEnter()`，`update` 在软休眠期间持续 `cancelScreenSaver()`，标记被守护清除后同步清内存休眠标志。`main.cpp` 对 `SDL_JOYDEVICEADDED` 调 `window.cancelScreenSaver()`，手柄接入也退出屏保。
- **休眠低功耗与恢复**：休眠保存并切换全部 CPU `scaling_governor` 为 `powersave`（最低 299MHz），`iw dev wlan0 set power_save on`（保持 Wi-Fi 关联不断网）。按键/触摸唤醒（`v168SoftSleepWake`）与手柄回连唤醒脚本三路幂等恢复原 governor（`ondemand`）和 Wi-Fi `power_save off`。蓝牙保持开启用于手柄回连唤醒（非可发现模式），GPS 模块未加载处于断电空闲。
- **收藏 SIGSEGV 修复**：根因为自动收藏合集 `SystemData::getTheme()` 为 nullptr（gdb 现场抓到 `ThemeData::hasView` 空指针调用）。跳转前补 `loadTheme()`，列表使用 `basic` 视图且 `playViewTransition` 尊重 `forceImmediate` 立即定位 `(0,0)` 显示，点收藏不再崩溃黑屏重启。
- **CI 产物（run `52121198057`，v168-ci 提交 `ade79aa`，全绿）**：artifact `v168-rocknix`（ID `17981487885`）；`boot-rocknix-v168.img` 10,936,320 B sha256 `57f1a71e2b807c1a2d88be744bfe87b5b9f2258934494808b30621738b206605`；`v168-rocknix-rootfs.simg` 2,250,782,704 B sha256 `ce4475edf3b8cba93e9b7e39ccc04d13c29c1dc93cba9de1702593769f0f569c`。

### 11.11 2026-12-29 USB 改 OTG 角色管理（去掉 RNDIS 网络/串口，默认 device、OTG 自动 host、手动 OTG 5V 确认）

- **需求**（用户 2026-12-29）：ROCKNIX 的 USB 口要像手机一样用 OTG —— 去掉 USB 网络和串口；默认 device；插入 OTG 适配器/设备时自动切 host，拔出切回 device；插普通设备需要供电时可在设置里手动开 OTG 模式（输出 5V）；热插拔；**仅手动开启 OTG 模式时**弹窗确认并告知会输出 5V（自动识别不弹窗）；UI 与弹窗 Switch 风格。
- **删掉的旧实现**：
  - `v168-rndis.service` / `v168-rndis.sh`（纯 RNDIS 网络）、`v168-usb-role-guard.service` / `v168-usb-role-guard.sh`（每 3 秒强制 device）、设备 quirk `overlay/usr/lib/autostart/quirks/devices/V168 (minimal)/010-usb_network`（开机自动 `usbgadget network`）。
  - initramfs 的 USB 串口 gadget：`patch-initramfs.py` 去掉 `MARK_USB`（`v168ser`、`acm.gs0`→`/dev/ttyGS0`）、`usb-conn-gpio.ko` 注入和切换 systemd 前的 UDC 清理；`rocknix.yml` 去掉 `debug_boot` 输入、调试版 `boot-rocknix-v168-debug.img` 与 `v168-rocknix-debug` artifact（见 6.1）。
  - `usr/config/autostart/v168-usb-network` 保留为 `exit 0` 的占位脚本，用于覆盖旧版留在 `/storage/.config/autostart/` 的同名脚本；`v168-usb-mode.sh` 启动时还会删掉旧版可能留在 `/storage/.config/system.d`、`/storage/.config/systemd/system` 里的 `v168-rndis` / `v168-usb-role-guard` / `v168-usb-setup` / `v168-serial-getty` 单元和 `/storage/.config/autostart/v168-usb-setup`、`v168-serial-getty`，并解绑旧 configfs gadget（只解绑/删软链，不 rmdir）。
- **内核（`v168-rocknix-7.0.10`，头 `ab4eaf8d2`）**：
  - `drivers/usb/common/usb-conn-gpio.c` 新增模块参数 `force_role`（`auto` / `host` / `device`，0644；路径 `/sys/module/usb_conn_gpio/parameters/force_role`）与只读诊断参数 `id_level`（0444，1=普通线/设备，0=OTG 适配器）。`host` 强制 `USB_ROLE_HOST` 并由驱动 `regulator_enable(ncp1854_otg)` 打开 5V 升压；`device` 强制 `USB_ROLE_DEVICE` 并关闭升压；写参数时 `mod_delayed_work(..., 0)` 立即重算角色；值用 `sysfs_streq` 解析（sysfs 写入带结尾换行，`echo host > ...` 传进来是 `"host\n"`，用 `strcmp` 会误判 `-EINVAL`，第二次构建 `52434427047` 已修）。
  - **自动模式仍是事件驱动，不轮询 ID 脚**：插拔 OTG 适配器由 ID/VBUS GPIO 双边沿中断触发 `usb_conn_detect_cable()` 切角色 + 开关 5V（`usb_conn_detect_cable` 里原 `dev_warn("repeated role")` 改 `dev_dbg`）。
  - `mt6735-v168-min.dts` 修正开机首次读 ID 的时序：把 ID 脚 pinctrl（`bias-pull-up`）从 `&usb2` 拆成 `usb_otg_id_pins` 放到 `usb-connector` 节点（driver core 在 `usb-conn-gpio` probe 前应用），`&usb2` 只保留 `usb_otg_vbus_pins`（GPIO83 `USB_DRVVBUS`）。此前空闲时出现 `role=host` 的怀疑根因就是 probe 时上拉尚未生效；`id_level` 留给真机核对极性（若空闲读到 0，则要查 pinctrl 或 `GPIO_ACTIVE_LOW`）。
- **用户态**：
  - `v168-usb-mode.service`（`After=local-fs.target systemd-udevd.service`，`Before=旧 v168-rndis / v168-usb-role-guard / v168-usb-setup / v168-serial-getty / multi-user.target`，`Restart=always`）+ `/usr/sbin/v168-usb-mode.sh`：开机清理旧单元后按 `/storage/.config/v168-usb-otg`（`1`/`0`，默认 0）应用 `force_role`；`/run/v168-usb-otg` 是当前状态（ES 读）；`/run/v168-usb-otg-req` 是 ES 请求（`on`/`off`）；每 1 秒消费请求与 udev 事件。
  - `usr/lib/udev/rules.d/99-v168-usb.rules`：主机模式下 USB 设备 add/remove（`SUBSYSTEM=="usb"`、`DEVTYPE=="usb_device"`、`KERNEL=="*-*"`，不含 root hub 和接口）时调用 `v168-usb-mode.sh usb-add|usb-remove`，只往 `/run/v168-usb-dev-event` 记事件。
  - 手动 OTG 模式下收到 `remove` 且 `/sys/bus/usb/devices` 里已无 `[0-9]*-[0-9]*` 设备（等 1 秒再确认，避免 udev 早于 sysfs 消失）→ 自动退出手动模式，写 `force_role=auto`、状态 0；若 ID 高（普通线）即回 device，若 ID 低（OTG 适配器还插着）保持 host。旧内核没有 `force_role` 时回退写 `/sys/class/usb_role/*/role`（无 5V 升压，仅保证默认 device 能充电）。
  - `v168-cache-log.sh` 的 USB 段改为记录 `force_role` / `id_level` / `/run/v168-usb-otg` / `/sys/bus/usb/devices`，不再调用 `usbgadget`/`udhcpd`。
- **ES（Switch 风格）**：`es-custom/systemview.patch` 新增 `es-app/src/guis/GuiV168Otg.h/.cpp`，`GuiMenu.cpp` 在「系统设置」后加一行「USB OTG 模式」（`iconSystem`，进 `GuiSettings` 全屏深色页）：一个「手动 OTG 模式」开关（`SwitchComponent`）+ 当前状态行（`/run/v168-usb-otg` 与 `/sys/class/usb_role/*/role`）。手动打开时 `pushGui` 一个 `GuiV168OtgConfirm`：深色圆角面板（主题 `_inc/ui/panel.png` + `pill.png`，配色 `1B1E24`/`252932`/`00E5CC`）、标题「开启 USB OTG 模式？」、正文说明输出 5V 并提醒确认外接设备支持、底部「取消」（默认焦点）/「开启」两个胶囊按钮、提示「A 确认 · B 取消 · 也可触摸」；点「取消」/B/面板外把开关拨回关；点「开启」/A 写 `/run/v168-usb-otg-req=on`。关闭开关直接写 `off` 不弹窗。自动识别 OTG 设备由内核完成，不弹窗。新 ES 二进制 `ba1feb98acc7ad929032920cb9861142de01454c8aff94b509ce9e43e60c42d2`（10,362,096 B），`build-es-custom` run `52430137605` 构建，已进 `rocknix/prebuilt/emulationstation` 并更新 `PATCHED_ES_SHA256`。
- **CI 产物（run `52434427047`，v168-ci 提交 `000fd8e`，内核 `ab4eaf8d2`，全绿）**：artifact `v168-rocknix`（ID `18108662654`）；`boot-rocknix-v168.img` 10,936,320 B sha256 `4479e50a36dbd2eb2b32b2032a51e562c1db0aea066f0ce43204fb5a497c690c`；`v168-rocknix-rootfs.simg` 2,250,799,088 B sha256 `6bc1fab68b69459b16ee14da2241fad7f5a5d15744888b357643ced53f75624b`；`SYSTEM` 2,231,103,488 B sha256 `edd2a83def447a871dd6d30669de67e8e1074a892a842c37659a2545928dabfc`；`initramfs.cpio.gz` 2,891,809 B sha256 `5d9627e12af0ebefb2588e3f4f32cc14e1c4824d447bd4a99112335117e90e35`。rootfs 自检通过：新服务/启用链接/udev 规则在、旧的 `v168-rndis`/`v168-usb-role-guard`/`010-usb_network` 不在；`patch-initramfs.py` 断言 init 里不再有 `v168ser`/USB 串口。第一次构建 run `52430868072`（内核 `1e3fc4576`）之后又补了两处：`force_role` 用 `sysfs_streq` 容忍结尾换行；`v168-usb-mode.sh` 启动时也删掉旧 autostart 的 `v168-usb-network` / `v168-usb-role-guard`（防旧脚本在 rsync 覆盖前先启动 `usbgadget network`）。
- **真机验证步骤（本版构建时手机不在线，待测）**：
  1. `fastboot flash boot boot-rocknix-v168.img` + `fastboot flash linux v168-rocknix-rootfs.simg`（**内核与 rootfs 必须同刷**：旧内核没有 `force_role`，手动 OTG 打不开 5V）。
  2. 不插线开机：`cat /sys/class/usb_role/*/role` 应为 `device`，`cat /sys/module/usb_conn_gpio/parameters/id_level` 应为 `1`，`force_role`=`auto`，`/run/v168-usb-otg`=`0`，充电正常。若 `id_level` 空闲为 `0`，先查 ID 极性/pinctrl 再继续。
  3. 插 OTG 适配器 + U 盘/键盘：`role`=`host`、`force_role`=`auto`，U 盘/键盘被识别、5V 有输出，**无弹窗**；拔掉适配器回 `device`。
  4. 设置 →「USB OTG 模式」：拨开开关 → 弹确认框（5V 警告）；取消 → 开关回关、`force_role` 仍 `auto`；再开 → 确认 → `/run/v168-usb-otg`=`1`、`force_role`=`host`、`role`=`host`，5V 输出；接普通设备可用；拔掉设备约 2 秒内 `/run/v168-usb-otg`=`0`、`force_role`=`auto`、`role`=`device`；手动拨关同样回 `auto`。
  5. 重启（手动模式开着时）：开机仍为 `host`（配置持久化在 `/storage/.config/v168-usb-otg`）；关掉后重启回 `auto/device`。
  6. 确认旧通道已消失：`ip a` 无 `usb0`/`169.254.*`，`/dev/ttyGS0` 不存在，`systemctl status v168-usb-mode` 正常，旧 `/storage/.config/system.d` 单元已被清掉。

### 11.12 咪咕 CM GamePad 手柄中间层（2026-12-29）

咪咕 CM GamePad **不是标准蓝牙 HID 手柄**：固件说的是私有 RFCOMM 串口协议，系统与 RetroArch 原生无法识别，
必须有一个用户态中间层翻译。参考用户提供的 Windows 适配包（`blepad_ui.py` / `pad_link.py` / `serial_raw.py`）提取了
协议格式、通道策略与重连经验，所有 Windows 专属实现（COM 口 / BthModem / 注册表 BTHPORT / `AF_BTH` ws2_32 / ViGEm /
winmm / HID「其他手柄」/ XInput 震动转发 / tkinter UI）全部不移植——Linux 下非咪咕手柄直接由内核 HID / xpad 原生支持，
不需要接管翻译。

#### 11.12.1 边界原则（用户明确要求）

1. **绑定的是蓝牙设备（MAC），没有 1P/2P 槽位**（2027-01-01 改）：配置是一份绑定设备列表 `bindings`，可绑定多只，
   不设上限；列表为空 = 完全不碰（不扫描、不配对、不连接、不建虚拟手柄）。
2. **只影响列表里的那只手柄**：不自动识别附近手柄、不自动顶替绑定 MAC；没被绑定的咪咕手柄也不去碰。
   玩家号位（1P/2P）不在设置里指定，而由**实际连接先后**决定（见 11.12.4）。
3. **不影响其它蓝牙设备**：其它蓝牙手柄照常走 BlueZ / HID。`v168-bt-up.sh` 原有的开机 `bluetoothctl connect` 自动回连
   **只跳过 `migupad.json` 里已绑定的具体 MAC**，绑定列表为空或其余已配对设备的行为与原来完全一致。
   咪咕守护平时绝不常驻 default-agent：只有给某个已绑定但未配对的 MAC 做 `pair` 时，才临时拉起一个 `bluetoothctl`
   子进程注册 `KeyboardDisplay` agent、自动应答 `0000`，配对结束进程退出（D-Bus 断开即注销该 agent），不会劫持
   系统里其它设备的配对弹窗。蓝牙配对全局加锁 `PAIR_LOCK`。

#### 11.12.2 协议与键位（取自 Windows 包并核对）

- 12 字节帧：`FF 09 82 | B1 | B2 | LX | LY | RX | RY | BATT | CHK | 55`。
  - 校验：`CHK == (0x1000 - sum(f[2:10])) & 0xFF` 且 `f[11] == 0x55`。
  - `B1` 位：`0x01 LB`、`0x02 LT`、`0x04 UP`、`0x08 DOWN`、`0x10 LEFT`、`0x20 RIGHT`、`0x40 RB`、`0x80 RT`。
    **LT / RT 是数字位**（映射到 Linux `ABS_Z` / `ABS_RZ` 输出 0 或 255），没有模拟扳机行程。
  - `B2` 位：`0x01 A`、`0x02 B`、`0x04 X`、`0x08 Y`、`0x10 咪咕键(GUIDE)`、`0x20 BACK`、`0x40 START`、`0x80 POWER`。
  - `BATT`（f[9]）：`<=100` 为电量百分比，`0xFF` 为充电中（写进状态文件供设置页显示）。
- 默认键位（`migu_proto.DEFAULT_MAP`，同 Windows 默认映射）：A/B/X/Y → Xbox 布局 `BTN_SOUTH/EAST/WEST/NORTH`，
  LB/RB → `BTN_TL/TR`，BACK → `BTN_SELECT`（SELECT），START → `BTN_START`，**咪咕键 → R3（`BTN_THUMBR`）**、
  **POWER 键 → L3（`BTN_THUMBL`）**；十字走 `ABS_HAT0X/ABS_HAT0Y`（支持斜向，相反方向抵消）；左右摇杆死区各 12%。
- **Linux 坐标方向（与 XInput 相反的关键差异）**：Linux `ABS_Y` 向下为正（SDL / Linux 手柄惯例，推上为负），而 XInput
  Y 向上为正（Windows 版 `ly` 取了负号）。因此 Linux 版 `lx = (f[5]-128)`、`ly = (f[6]-128)` 都**不取负号**
  （推上 `ly` 输出 `-32767`），单测专门断言了这一点防止照搬 Windows 负号导致上下颠倒。
- 组帧器 `extract_frames` 做流式同步：支持半包、粘包、噪声丢弃、末尾保留 `FF` 或 `FF 09` 前缀；校验失败只前进 1 字节
  重找 HEAD（Windows 版一次丢 12 字节，错位时会连吞好帧）。
- 硬件限制：咪咕手柄本身没有震动通道（`PadLink.write` 在 Windows 包中就是空实现），Linux 版不提供震动转发。

#### 11.12.3 链路策略与重连

- RFCOMM 直连：`ctypes` 调 libc `socket(31, SOCK_STREAM, BTPROTO_RFCOMM=3)`，不依赖 Python 是否编译了
  `socket.AF_BLUETOOTH` 支持；`sockaddr_rc` 为 9 字节（`family` 2 字节 + 逆序 `bdaddr` 6 字节 + `channel` 1 字节），
  非阻塞 `connect` + `select` 超时（默认单通道 4 秒）+ `getsockopt(SOL_SOCKET, SO_ERROR)` 取真实结果，超时直接 close
  不留悬挂 socket；启动包装 `v168-migupad.sh` 会先 `modprobe bluetooth rfcomm`（`BT_RFCOMM=m` 已在模块树中）。
- 通道顺序：**上次记忆通道 → 原厂通道 5 → 1..20 去重**。connect 成功后还须在给定时间（0.9 秒，帧率约 17 Hz）内
  收到至少一帧合法咪咕帧才认定数据通道；总预算 15 秒；超时/不可达类错误（`ETIMEDOUT`/`EHOSTUNREACH`/`ENETUNREACH`/
  `ECONNABORTED`）连续 2 次即停止本轮扫描进入退避（对应 Windows 的 `max_timeouts=2`）。连通后把该通道持久记入
  `/storage/.config/v168-migupad-channels.json` 供下次直连。
- 建链全局加锁 `CONN_LOCK` 串行寻呼（多路同时 paging 会互相打断），但**读数据不持有 `CONN_LOCK`**，某一路掉线重连
  不影响另一路正常接收。
- 防卡键与掉线：超过 **1.5 秒**无合法帧向虚拟手柄写中立状态松开全部按键/摇杆/扳机；超过 **3 秒**无数据关闭 socket
  重连；每轮重连间隔 1.5 倍退避（普通上限 4 秒）。回连成功后立即以首帧状态刷新手柄，首帧字节不丢。
- 线程安全与配置热更：每只绑定设备一个独立 worker（`PadWorker`），带 `gen` 代际号，旧线程晚退出时不能把新 worker 刚建立的
  在线状态改回离线；守护主循环监测配置文件 mtime 变化（或响应 systemd 重启）只增删/重启变更的 MAC worker，互不影响。

#### 11.12.4 虚拟手柄生命周期（按普通手柄规则，玩家号位由连接先后决定）

本机 RetroArch 默认 `input_overlay_hide_when_gamepad_connected = true`（检测到手柄接入就隐藏屏幕触摸虚拟手柄），
且 Linux 下 `/dev/input/jsX` / SDL 手柄号位按设备注册先后分配。咪咕手柄的 uinput 虚拟手柄遵循与普通手柄相同的规则：

- **连上那一刻才创建**：某只绑定咪咕 RFCOMM 链路建立并收到合法帧后，才为它创建自己的 uinput 节点；普通手柄
  （xpad / HID）是内核在设备连上时注册 input 设备，两者按同一时间线排序 —— 普通手柄先连就是 1P，咪咕后连就是 2P；
  反过来咪咕先连就是 1P。
- **断开立即销毁**：链路断开（对端关闭 / 3 秒无数据）就销毁该设备的虚拟手柄；断开重连与普通手柄一样重新注册、
  重新排到后面，不保留旧号位。绝不为离线设备预建节点。
- **不绑定不创建**：没有任何绑定咪咕在线时不存在任何虚拟手柄，不会让 RetroArch 误判"已接手柄"而藏掉屏幕触摸手柄。
- uinput 身份：`BUS_USB`、`VID 0x045E` / `PID 0x028E`、名称 `Xbox 360 Controller`，SDL / EmulationStation / RetroArch
  按标准 Xbox 360 布局直接识别。其 `/proc/bus/input/devices` 的 `Sysfs` 路径为 `/devices/virtual/input/inputN`
  （不含 `uhid`），不会被原蓝牙 HID（uhid）唤醒计数误算。

#### 11.12.5 文件与模块/接口接口清单

| 文件 / 路径 | 说明 |
| --- | --- |
| `usr/lib/v168-migupad/migu_proto.py` | 纯函数协议层：常量、帧构造/校验、`extract_frames`、`decode_frame`、`battery_info`、默认映射表 |
| `usr/lib/v168-migupad/migupad.py` | 守护主程序（纯 Python3 标准库）：uinput 封装与 `VirtualPadSet`（按 MAC 连上建/断开销）、`rfcomm_connect` / `open_link`、临时配对 agent、`PadWorker`（每绑定设备一个）、扫描与 `Daemon` 主循环 |
| `/usr/sbin/v168-migupad.sh` | 启动包装：等 `hci0`（最多 60 秒）、`modprobe bluetooth rfcomm`、等 BlueZ `bluetoothctl show` 可用并 `power on`，再 `exec /usr/bin/python3 -u .../migupad.py`（日志进 journald） |
| `v168-migupad.service` | `Type=simple`，`After=v168-bt.service bluetooth.service`、`Wants=v168-bt.service`、`Restart=always`、`TimeoutStopSec=15`，已加入 `multi-user.target.wants` |
| `/storage/.config/v168-migupad.json` | 唯一配置：`{"bindings":[{"mac":"AA:BB:...","name":"CMGamepad"}, ...]}`（绑定设备列表，按 MAC 去重；兼容旧版 `p1`/`p2` 槽位格式自动迁移为列表）；支持运行中热重载 |
| `/storage/.config/v168-migupad-channels.json` | 每只成功连接过的 MAC → RFCOMM 通道号的记忆表 |
| `/run/v168-migupad-status.json` | 守护写、ES 读：紧凑 JSON，`{"bindings":[{"mac","name","state","text","channel","batt","charging","fps"}, ...]}`（`state` 含 `pairing`/`pair_fail`/`connecting`/`wait_pad`/`wait_bt`/`on`/`error` 等） |
| `/run/v168-migupad-online` | 守护写：当前在线的已绑定咪咕设备数（`0`..N），供软休眠唤醒脚本计数（见 11.12.7） |
| `/run/v168-migupad-scan-req` | ES 写（内容是一个 token 字符串）请求搜索；守护读后删除该文件 |
| `/run/v168-migupad-scan.json` | 守护写：`{"req":"<token>","ts":...,"devices":[{"mac","name","migu","paired"},...]}`（**只列名字像咪咕的设备**——名字含 cmgame / gamepad / migu / cm game / 咪咕；**已配对的咪咕设备即使当前没在广播/没开机也会列出**，方便直接在咪咕页选中连接；最多 20 条，`req` 回显用于 ES 判断是不是本次结果） |

平时后台守护**绝不主动 inquiry 扫描**；只有用户在设置页点「搜索」或「重新搜索」写了 `scan-req` 文件时才做一次约
8 秒的临时扫描。排错通道：SSH 后 `journalctl -u v168-migupad.service`，或看 cache 分区 `/cache/v168/boot.log`
（`v168-cache-log.sh` 已加入 `v168-migupad` 的运行状态、最近 60 行日志、status JSON 和 online 计数值）。

#### 11.12.6 ES 设置页（`es-custom` 分支 `GuiV168Migu`）

- 入口：设置 →「手柄与传感器」→「咪咕手柄」，打开自绘全屏深色页 `GuiV168Migu`（`0x1B1E24` 底、选中行柔青 `0x00E5CC` 配深字，
  字体 `DroidSansFallbackFull.ttf`，支持手柄上下/A/B 与触摸点击，列表超长自动滚动）。
- **主页（绑定设备列表，没有 1P/2P）**：每行显示已绑定设备名 + MAC 尾号 + 实时状态（`已连接 76%` / `配对中…` / `未连接` 等），
  点某行进入设备详情页；底部两行固定为「＋ 添加 / 连接咪咕手柄（搜索附近设备）」与「手柄检测（按键 / 摇杆测试）」。
  副标题显示已绑定数量、在线数量与「玩家顺序按实际连接先后自动分配」。
- **设备详情页**（`mPage=2`）：显示设备名/MAC/状态，提供「重新连接（立即重试配对 / 连接）」「移除绑定（3 秒内点两次确认）」「返回」。
- **添加设备页**：进入即自动触发一次后台搜索；列出名字像咪咕的设备（含系统里已配对的咪咕设备，即使当前没在广播/没开机）；
  点选未绑定设备 → 写入 `bindings` 列表并后台 `systemctl restart v168-migupad.service`，守护自动 PIN `0000` 配对并连接。
  页面文案明确提示「咪咕手柄请在此页连接，不要用普通蓝牙设置」——咪咕不是 HID，在原生蓝牙设置里连不上属正常。
- CMakeLists.txt 同步登记 `GuiV168Migu.h/.cpp`（ES 的 CMake 用显式源文件列表，不是 glob）。

#### 11.12.7 软休眠回连唤醒（与普通蓝牙手柄同一套恢复逻辑）

现有软休眠（`SystemView::v168SoftSleepEnter()`）只关背光（写 0）、CPU 切 `powersave`、Wi-Fi 开省电，**不 suspend
系统、不冻进程、蓝牙保持开启**，标志文件是 `/tmp/v168-sleep-on`；进入休眠时 ES 生成 `/tmp/v168-sleep-wake.sh` 循环
统计 `/proc/bus/input/devices` 中 `uhid` 行数，数量比休眠期间最低值多出 1（连续 2 次确认）就删 `$ON`、恢复背光
（`/tmp/v168-sleep-bright`）、恢复 CPU governor（`/tmp/v168-cpu-gov`）、关 Wi-Fi 省电；`SystemView::update` 检测到
`$ON` 消失后清理 `mSoftSleep` 与 `setAllowSleep(true)`。

咪咕手柄接在这里的方式：

- **回连唤醒共用原脚本**：守护维护 `/run/v168-migupad-online`（当前在线的已绑定咪咕设备数）。ES 生成的唤醒脚本把
  `base` 和每轮的 `now` 从「`uhid` 数」改为「`uhid` 数 + 咪咕在线数」（对读不到文件或非数字内容容错为 0）。
  咪咕回连时在线数 +1 超过 base，触发的正是原脚本**一模一样**的恢复背光 / CPU / Wi-Fi 代码。咪咕离线回落时原脚本
  已有的 `if now < base then base = now` 向下自适应逻辑会同步调低基数，下次回连仍能触发。
- **休眠断链后由主机去敲手柄**：咪咕手柄休眠断开 RFCOMM 后不像 HID 手柄那样主动回连主机（Windows 包经验也是主机去
  连它）。因此守护在软休眠期间（检测到 `/tmp/v168-sleep-on` 存在）保持低频重试连接（退避上限放宽到 6 秒，单次
  非阻塞连接超时收手）：用户按一下咪咕电源键叫醒手柄后，最多约几秒内主机连上它 → 在线数 +1 → 自动亮屏恢复。
- **连着时的按键唤醒**：软休眠时若咪咕手柄本就没有断链（设备在线、虚拟节点存在），手柄按键写入 uinput 后进入
  EmulationStation 的 `SystemView::input()`，命中现成的 `if (mSoftSleep && input.value != 0) v168SoftSleepWake()`
  按键唤醒路径，无需额外代码。

#### 11.12.8 自检与待真机验证项

- CI 自检：`rocknix/test-migupad.py` 共 **63 项**纯 Python 断言（组帧/抗错位、键位与 Linux Y 方向、扳机与死区、uinput
  1116 字节布局与 `input_event` 24 字节、绑定列表读取/旧版 p1/p2 迁移/按 MAC 去重、虚拟手柄按连接先后创建/断开即销毁/
  重连重排/不预建离线节点、`sockaddr_rc` 10 字节/字节序/通道偏移、`open_link` 通道选择/记忆直连/连续 2 次超时收手，
  以及 `_read_loop` 首帧/EOF 与 1.5 秒静默松键、3 秒无数据超时重连），由 `build-rootfs.sh` 在叠完 overlay 后立即执行
  （设 `PYTHONDONTWRITEBYTECODE=1` 并清理 `__pycache__`），并在 squashfs 自检 `has_migupad` 里核对守护、协议、
  启动脚本、unit 文件与启用软链齐全。开发机无 Python 解释器，均由 CI 执行；唤醒脚本计数片段在开发机上做过
  `sh -n` 与模拟 0→1 回连触发测试。
- 尚未上真机验证（需要在设备上确认）：
  1. 绑定后 PIN `0000` 自动配对在真机 BlueZ 上的提示文本与耗时（若手柄未进配对模式会反复重试，状态显示「配对失败，重试中」）。
  2. Linux 下非阻塞 RFCOMM connect 对手柄休眠/寻呼的实际超时秒数，以及咪咕实际数据落在哪个通道（优先记通道记忆）。
  3. 按键映射（尤其扳机数字位与十字斜向）、摇杆死区手感、以及两只咪咕同时连接时的稳定性。
  4. 软休眠下按键唤醒（未断链）与关机/休眠重连唤醒（回连计数）的实际亮屏时间与背光恢复值。

#### 11.12.9 CI 产物（全绿，未上真机）与刷写步骤

- **ES 编译**：`build-es-custom` run **`53156355268`**（`es-custom` 分支提交 `d680430`），产物 `emulationstation`
  **10,625,072 B**，sha256 `2ef9a71b3d0604467652cc04a0382cad2e9d118c9ef610d8eff9c5d2bd7ce68d`，已放入
  `rocknix/prebuilt/emulationstation` 并更新 `PATCHED_ES_SHA256`。
- **完整 rootfs 出包**：`rocknix` run **`53158111764`** **completed / success**（v168-ci `main` 提交 `3ab08fe`，内核分支
  `v168-rocknix-7.0.10` 未改，内核提交 `6e22c585c`）。
  - artifact `v168-rocknix`：ID **`18408659182`**（30 天保留）。
  - CI 自检全过：**59 项咪咕单测全部通过**、squashfs `has_migupad` 检查 OK、新 ES 的 `PATCHED_ES_SHA256` 强哈希断言 OK。
  - 中间验证：绑定列表版守护先由 run `53156109245`（v168-ci `7cf493a`）全绿验证通过（59 项单测、artifact ID `18409580048`）。
- 文件精确大小与 sha256（取自 CI 日志 `SHA256SUMS` / `rocknix-info.txt`）：
  - `boot-rocknix-v168.img`：**10,936,320 B**，sha256 `974bcc1a7b5b3a03a2d8db8907c4e42c7b093d0d591fe1044b903710e0fcf529`
  - `v168-rocknix-rootfs.simg`：**2,250,930,160 B**，sha256 `710bc3fe193c7c7b87e610133483c92305ef9ec3617520b76ac4fd914157275a`
  - `SYSTEM`（squashfs）：**2,231,234,560 B**，sha256 `b40cc0f511e1f99bb868d7db6e9ee7eb7ee821df400a32578993ef481cad8878`
  - `initramfs.cpio.gz`：2,891,809 B，sha256 `5d9627e12af0ebefb2588e3f4f32cc14e1c4824d447bd4a99112335117e90e35`（未变）
- **刷写**：本次内核与模块版本未变，**只刷 rootfs 即可**（新 ES、中间层守护、unit、`v168-bt-up.sh` 改动都在 rootfs 的 SYSTEM 里；
  刷 `linux` 分区不清除 `/storage` 用户数据与已存设置）：
  ```
  fastboot flash linux v168-rocknix-rootfs.simg
  ```
  （若当前 boot 分区里的内核不是 `v168-rocknix-7.0.10` 这条线，则 boot 也一起刷：`fastboot flash boot boot-rocknix-v168.img`。）
- **上真机验收步骤建议**：
  1. 进系统后「设置 → 手柄与传感器 → 咪咕手柄」→ 点「＋ 添加 / 连接咪咕手柄（搜索附近设备）」→ 列表自动搜索
     （咪咕手柄先开机，名字应为 CMGamepad；**系统里已配对的咪咕也会列出**）→ 点选要绑的那只 → 自动 PIN 0000 配对并连接，
     约几秒后回主页显示「已连接 xx%」。**不要用普通蓝牙设置去连咪咕**（不是 HID，连不上属正常）。
  2. 点已绑定项进入设备详情页，可「重新连接（立即重试）」或「移除绑定」。
  3. 验证玩家顺序：先连一只普通蓝牙手柄（1P），再让咪咕连上（2P）；反过来咪咕先连则咪咕是 1P。断开咪咕重连后会排到后面。
  4. 打开 RetroArch 游戏测按键、十字、双摇杆与 LT/RT；息屏后按手柄电源键/按键测试回连亮屏。
  5. 异常时取日志：`journalctl -u v168-migupad.service -b`，或回 Android 后读 cache 分区 `/cache/v168/boot.log` 中的
     `--- v168-migupad (咪咕中间层) ---` 段。

#### 11.12.10 2027-01-01 真机热更新联调：首次连接成功 + 3 个真机 bug 修复

设备当时内核已是第 155 条修复版（`6e22c585c`），但 rootfs 还是旧版（ES `a804df21…`、旧 `migupad.py`）。用 SSH 把新文件放到
`/storage/.cache/v168-hot/` 并 `mount --bind` 到 `/usr/bin/emulationstation`、`/usr/lib/v168-migupad/migupad.py`、
`/usr/sbin/v168-bt-up.sh`，重启 `v168-migupad` 与 `essway` 做热验证（临时生效，重启回旧版）。真机联调发现并修复：

1. **PIN 提示无换行导致配对卡死**：`bluetoothctl` 的 `[agent] Enter PIN code:` 不带换行，原来按行读取 `proc.stdout` 一直等换行，
   配对卡到 45 秒超时；改为非阻塞原始字节流 + 实时匹配 PIN/确认提示文本（`pair_device`）。同时把 `ConnectionAttemptFailed` /
   `InProgress` / `not available` 也识别为失败，失败后 8 秒重试而不是空等。
2. **`sockaddr_rc` 长度少 1 字节**：`struct sockaddr_rc` 2+6+1 按 2 字节对齐 `sizeof=10`，内核 `rfcomm_sock_connect` 要求
   `alen >= sizeof`，传 9 字节直接 `-EINVAL`；改为 10 字节并抽出 `rfcomm_addr()`，单测断言长度/字节序/通道偏移。
3. **RFCOMM 不支持 `getsockopt(SO_ERROR)`**：内核 `rfcomm_sock_getsockopt` 对非 `SOL_BLUETOOTH` 直接返回 `-ENOPROTOOPT(92)`，
   连接成功也被当失败；改用 `getpeername()` 判断是否建立。

真机结果：配对成功（`Paired: yes / Bonded: yes`）→ RFCOMM **ch5** 连上 → 状态
`{"bindings":[{"mac":"9C:54:1C:A0:18:90","name":"CMGamepad","state":"on","text":"已连接","channel":5,"batt":61,"charging":false,"fps":39.1}]}`；
uinput 生成 `Xbox 360 Controller`（`/devices/virtual/input/input6` → `/dev/input/js0`、`event3`），`/run/v168-migupad-online` = 1；
新 ES 页面经截图确认：无 1P/2P、显示「＋ 添加 / 连接咪咕手柄（搜索附近设备）」「手柄检测」与搜索页空态提示。
本轮修复提交 `041804b`（配对读取）与 `c1534e7`（RFCOMM 地址/判连）；**热更新仅为验证手段，重启会回旧版；永久生效仍需刷
`v168-rocknix-rootfs.simg`（boot 不用刷，内核已是最新 155 版）。**

### 11.13 Switch 风格「手柄检测」页（2026-12-29）

用来在机器上直接测试咪咕手柄以及任意蓝牙 / USB 手柄的按键、十字、摇杆漂移与扳机是否灵敏（Switch 设置里
「测试输入设备」那种按什么亮什么的手柄示意图界面）。

- **两个入口**：
  1. 「系统设置 → 手柄检测」（在「咪咕手柄」项下方新增独立入口 `addEntry("手柄检测", ...)`，测所有手柄）；
  2. 「系统设置 → 咪咕手柄」主页底部新增一行「手柄检测（按键 / 摇杆测试）」，绑定完咪咕手柄可直接进入试键。
- **画面与示意图**：自绘全屏深色页 `GuiV168PadTest`（`es-app/src/guis/GuiV168PadTest.h/.cpp`，背景 `0x161A22`），
  全部用主题 New-Switch2 自带的 `ninepatch-card.png`（圆角卡片/机身/十字块）、`circle.png`（ABXY 圆与摇杆圆点）、
  `ring.png`（摇杆圆环）、`pill.png`（返回按钮、肩键/扳机/SELECT/START 胶囊）染色绘制，不依赖外部新增图片素材：
  - 顶部：LT/RT 扳机胶囊（按下或行程 >100 点亮）与 LB/RB 肩键胶囊；
  - 左上：十字「上 / 下 / 左 / 右」四个圆角块，按哪个亮哪个（用汉字标签避免缺字形符号）；支持斜向同时亮两块；
  - 右上：ABXY 四圆，按 Xbox 布局 **Y 上、X 左、A 下、B 右**，文字标签直接写 `Y/X/A/B`；
  - 下方：左右摇杆外圈圆环 + 中心圆点按 `(x, y)` 实时偏移移动，下方 `L3`/`R3` 在摇杆按下时点亮；
  - 中部偏下：`BACK` / `START` 胶囊；
  - 左右侧栏：实时显示左右摇杆的 `X / Y` 偏移百分比（带正负号，**显示未经死区处理的原始轴值**方便检查摇杆漂移）与右侧 `LT / RT` 行程百分比；
  - 底部：「当前按下：A、十字上、LB…」实时列出所有处于按下状态的键名（无按键显示「无」）。
- **读取方式与多手柄切换**：页面在 `update()` 中直接用 SDL2 `SDL_GameController` 轮询
  （`SDL_GameControllerGetButton` / `SDL_GameControllerGetAxis`），不依赖 ES 的 `InputConfig` 键位映射配置，
  因此咪咕手柄（中间层输出的 Xbox 360 布局 uinput）和 Xbox / PS / Switch Pro 等手柄都能按标准布局直接测：
  - 每只手柄只在本页首次发现时 `SDL_GameControllerOpen` 一次并按 `SDL_JoystickInstanceID` 记录跟踪；拔出（`SDL_GameControllerGetAttached` 为 false）
    或页面析构时对应 `SDL_GameControllerClose` 一次（SDL 引用计数保证不会误关 ES 主输入模块正在使用的句柄）；
  - **自动跟随活动手柄**：同时连接多只手柄时，拿哪只手柄按下任意按键，画面就自动切换成那只手柄（0.5 秒防抖；
    只认明确按键按下，摇杆漂移不会把选中手柄抢走）。顶部副标题显示当前手柄名称和 `(序号/总数)`，未接手柄时显示提示。
- **防误退与吞键**：本页 `input()` 对所有手柄事件一律 `return true` 吞掉——**按 B 只会点亮示意图上的 B 圆，绝不会退出页面或点到下面的菜单**。
  退出方式两种：① 触摸右上角「返回」胶囊按钮；② 手柄上同时按住 `BACK + START`（进入页面 1 秒保护期后生效，单按 BACK 或 START 不会退出）。
  底部两行提示明确写了这些操作方式。

#### 11.13.1 CI 产物与刷写（2026-12-29，未上真机）

- **ES 编译**：`build-es-custom` run **`52483115098`**（`es-custom` 分支提交 `42c57fe`，全绿）；产物 `emulationstation`
  **10,494,064 B**，sha256 `565ee05c9a2eded2ae8be9789333aa51ac9377d06cc223d362c856ff6bf14b70`，已放入 `rocknix/prebuilt/emulationstation`
  并更新 `PATCHED_ES_SHA256`。首次提交 `9be906e`（run `52482450319`）因 SDL 扳机轴枚举名写成 `LEFTTRIGGER/RIGHTTRIGGER`
  编译失败，改为 `SDL_CONTROLLER_AXIS_TRIGGERLEFT/TRIGGERRIGHT` 后一次通过。
- **完整 rootfs 出包**：`rocknix` run **`52483684575`** **completed / success**（v168-ci `main` `fe62dc7`，内核仍 `ab4eaf8d2`），
  artifact `v168-rocknix` ID **`18129812522`**；50 项咪咕单测与 `has_migupad` 自检通过，新 ES 哈希断言通过。
  - `boot-rocknix-v168.img`：10,936,320 B，sha256 `c6da81dbe9a8d0ffa61dcffaf014ececf0d64644c343cbe02eb444ec52da3b06`
  - `v168-rocknix-rootfs.simg`：**2,250,844,144 B**，sha256 `99639b94e2df62938c77487af06759304a8ff5742e455ab0504cb4316a6407e0`
  - `SYSTEM`：2,231,148,544 B，sha256 `c41db232fdde0464f25ab0c782a19221a99d074b8e1fbc5ea034bbb502684420`
  - `initramfs.cpio.gz`：2,891,809 B（未变）
- **刷写**：内核未变，只刷 `fastboot flash linux v168-rocknix-rootfs.simg` 即可（不清 `/storage` 用户数据）。
- **上真机验收**：系统设置 →「手柄检测」进入；按任意键对应示意图点亮、推摇杆圆点移动、按扳机显示行程百分比；
  按 B 不退出；触摸右上「返回」或同时按 BACK+START 退出；连两只手柄时按哪只键切换哪只；咪咕手柄同样可按 Xbox 布局测试。

### 11.14 auto 模式角色漂移卡 host 自纠、手动 OTG 拔出回 device 与手柄 A/B/摇杆映射修复（2026-12-29）

#### 问题与现场根因

在 2026-12-29 晚间真机上复现并定位了三个问题：

1. **自动模式角色卡 `host` 不恢复**（本次用户点名优先修复）：
   - 现象：手机插着普通充电线充电（NCP1854 `online=1`、`Charging`），`id_level=1`（ID 脚为高，没有 OTG 适配器）、
     `force_role=auto`、手动 OTG 配置 `CFG=0`，但 `/sys/class/usb_role/*/role` 实际是 **`host`**。
   - 后果：USB 停在 host 时切掉充电器的 VIN 充电通路或持续输出 5V 耗电（历史「越充越少」现象复现）。
   - 当场验证：手动往 `/sys/class/usb_role/*/role` 写一次 `device` 后，角色立刻变 `device`、`DevCtl` 变为正常 B 设备态
     `0x99`、电池持续 `Charging` 并保持稳定。
   - 代码层根因（多处状态缓存漂移互不纠正）：
     - `usb-conn-gpio.c` 只看自己的 `info->last_role`，相同就早退，**不核对 `usb_role_switch_get_role()` 的实际角色**；
     - 更严重的是原代码 `usb_role_switch_set_role()` 返回非零错误时**照样把 `last_role` 更新成期望值**并返回，之后永远不再重试；
     - `mediatek.c` `mtk_otg_switch_set()` 只看 `role == glue->role` 就早退，不核对硬件 `DevCtl.HM` 和 `host_work` 是否挂起：
       例如 host 角色已记账但 `host_work` 多次重试仍未锁存 `HM`（现场日志曾出现 `host mode not latched yet (devctl=0x99), retrying`）时，硬件与记账状态就长期分离。
2. **手动 OTG 模式下拔出不自动回 `device` 且残留僵尸 USB 节点**：
   - MUSB 从 host 切走或物理线拔出时，旧 `1-1`（如 `ShanWan Q34` 手柄）的 sysfs 目录、`xpad` 绑定和 `/dev/input/js0` 有时残留在系统里，
     导致原来「看 `/sys/bus/usb/devices` 还有没有目录判断有没有拔设备」的逻辑误判设备还在，不退出手动 OTG。
3. **手柄 A 变返回 / B 变确认、左模拟摇杆推不动菜单**：
   - 上游 `es_input.cfg` 对 Xbox 布局写的是 `a`→button 1（物理 B/East）、`b`→button 0（物理 A/South），配合默认 `InvertButtons=true` 时
     变成「物理 A 返回、物理 B 确认」。真机用同 VID/PID/版本号的虚拟手柄实测 `InvertButtons=false` 后：**code 304（A）触发确认、code 305（B）触发返回**。
   - `Microsoft X-Box 360 pad`（GUID 尾段 `14010000`）配置块只写了老式 `joystick1left/up`，缺 ES 菜单 `isMappedLike("left")` 认的
     `leftanalogleft/right/up/down`，导致十字键（hat）能动菜单、左模拟摇杆推不动。补齐后用同 GUID 虚拟手柄实测左摇杆下推/右推能正常移动底栏高亮。
   - 附带清理：旧 `v168-ui-prefs`（v2 标记）内嵌 Python 有引号转义语法错误却照样写了标记文件，且留着一段错误的改 `a/b` 键码 id 逻辑；已全部重写干净。
4. **有线手柄「能枚举但中断数据为 0」现象（留观察，未在本轮定性）**：
   - 真机出现过部分 OTG host 会话里手柄枚举成功（`xpad` 绑定、`event`/`js0` 在、ES 弹出「手柄已连接」），但 `/dev/input/event3` 与裸 USB 中断 IN
     均长时间 0 数据（EP0 控制读描述符与中断 OUT 发灯包均正常）；同线同手柄在 PC 上测试正常（灯闪为其正常充电指示）。
   - 与 MUSB host 中断调度/角色重入有关；本次未用破坏性驱动解绑复现（之前解绑 `musb-mtk` 平台驱动导致 probe 死锁并引发关机卡在 NCP1854
     `post-OTG converge` 的教训已记录：**禁止在运行中的 ROCKNIX 上对 `musb-mtk` / `11200000.usb` 做 unbind 测试**）。
   - 上述角色幂等与用户态自纠修复消除了因角色卡死/反复重切导致的 host 状态异常诱因，重插 OTG 后是否还偶发中断无数据待下次上机观察。

#### 修复内容（内核 `v168-rocknix-7.0.10` 头 `f0449f22d` + rootfs `v168-ci` 提交 `8000d85`）

- **内核 `drivers/usb/common/usb-conn-gpio.c`**：
  - 重复角色早退前同时比较 `usb_role_switch_get_role(info->role_sw)`，与 `last_role` 或期望值不一致就不早退、重新下发角色；
  - `usb_role_switch_set_role()` 失败时不更新 `last_role`，并用 `usb_conn_queue_dwork(..., 250ms)` 最多重试 5 次；手动 `force_role` 改动时清零重试计数。
- **内核 `drivers/usb/musb/mediatek.c`（`mtk_otg_switch_set`）**：
  - `leaving_host` 改为 `glue->role == USB_ROLE_HOST || (devctl & MUSB_DEVCTL_HM)`（硬件实际还在 host 也按离开 host 处理，触发完整核心复位与 device session 重武装）；
  - 幂等早退增强：`role == glue->role == HOST` 时只有 `host_work` 挂起或硬件 `HM` 已置位才早退，否则打印 `host role cached without HM, restarting host work` 并重新调度 `host_work`；
    `role == glue->role == DEVICE` 时若硬件 `HM` 仍置位则不早退（日志 `device role cached while HM set, re-applying device switch`），真正执行切到 device。
- **rootfs `v168-usb-mode.sh`**：
  - `auto`（`manual=0`）模式下：每 1 秒核对 `id_level`（0→期望 `host`，1→期望 `device`）与实际角色 `/sys/class/usb_role/*/role`，**连续 3 秒不一致**才写角色开关自纠
    （避开正常插拔 20ms 去抖与几百毫秒锁存窗口；写 `device` 后顺带清理残留 host 设备节点）；每 5 秒检查 `force_role` 是否为 `auto`，不一致恢复为 `auto`。
  - `手动 OTG` 模式下：① OTG 适配器拔下（`id_level` 从 `0→1`）立即退出手动模式回 `auto/device`；② udev `remove` 计数增加后等 2 秒，若无新 `add` 计数增加
    （无新设备重新枚举，不受残留 sysfs 空目录误导）自动退出手动模式回 `auto/device`（2 秒内换插新设备 `add` 计数增加则保持手动 host）。
  - udev 事件改为 `/run/v168-usb-add-seq` 与 `/run/v168-usb-remove-seq` 独立计数文件（原子写入递增，避免 add/remove 覆盖同一文件丢事件）；
    `cleanup_stale_host_usb` 仅在角色已为 `device` 时对仍绑着 `usb` 驱动的设备做 `unbind` 清理僵尸 `js0`/接口，绝不影响 host 在线设备。
- **rootfs 手柄默认配置**：
  - `build-rootfs.sh`：默认 `/usr/config/emulationstation/es_settings.cfg` 写入 `<bool name="InvertButtons" value="false" />`；
    `/usr/config/emulationstation/es_input.cfg` 补 ShanWan `...11010000` 完整映射块与 `Microsoft X-Box 360 pad` 各块 `leftanalog` 摇杆项。
  - `overlay/usr/config/autostart/v168-ui-prefs` 重写为 **`v4` 标记**（在 `/storage` 的旧升级设备上首次开机只执行一次）：写入 `InvertButtons=false`、
    补齐 `es_input.cfg` 缺失的 `leftanalog` 和 `1101` 映射块（**不改动已有配置块**，带 XML 合法性校验，成功才写标记）；之后用户在 ES 里手动修改不会被覆盖。
- **离线验证（已通过）**：`bash -n`/`sh -n` 语法检查、`build-rootfs.sh` 的 `es_input.cfg` 修改与自检在真实上游文件上运行通过、`v168-ui-prefs` 沙箱幂等测试、
  `v168-usb-mode.sh` 6 组状态机沙箱测试（auto 漂移卡 host 自纠、正常插 OTG 不误判、手动非 OTG 保持 host、手动拔 OTG 回 device、remove 无新设备退出、
  `force_role` 漂移恢复 auto）全部通过。
- **自检说明**：CI 日志里自检标题仍显示旧文案 `ES 手柄映射默认 InvertButtons=false（物理 A 确认、物理 B 返回）且不改 es_input.cfg`，
  这是 `build-rootfs.sh` 里保留的旧 `check` 描述字符串；实际自检函数已改为 Python XML 解析断言 `InvertButtons=false` 且 `es_input.cfg` 的 `1101`/`1401` 块含完整 `leftanalog` 映射
  （v4 脚本本来就负责补映射，并非不改 `es_input.cfg`）。

#### CI 全绿产物（run `52555260085`，v168-ci 提交 `8000d85`，内核 `f0449f22d`）

- 工作流：`rocknix` run **`52555260085`** **completed / success**，内核 job 与 rootfs job 均 success，全部自检 OK。
- artifact：`v168-rocknix`，ID **`18158858833`**（`https://github.com/kesry-mobile/v168-ci/actions/runs/52555260085/artifacts/18158858833`）；
  内含 ES 二进制 sha256 `565ee05c9a2eded2ae8be9789333aa51ac9377d06cc223d362c856ff6bf14b70`（含 USB OTG 模式页/5V 确认弹窗、咪咕手柄与手柄检测页）。
- 文件精确大小与 sha256：
  - `boot-rocknix-v168.img`：**10,936,320 B**，sha256 `334f31decedd7df063dd9218e0fd727089bc9ef8534e7b4c6f7ba6acf309f0b2`
  - `v168-rocknix-rootfs.simg`：**2,250,852,336 B**，sha256 `e41d4b4922e488df7e33ea65d3efd5066c52fdf69b9da9ecfe6570e071f1149a`
  - `SYSTEM`（squashfs）：2,231,152,640 B，sha256 `82f2d06a48ad418124dd9025a52f6c271017d28321c7fe775bfd0251bf16e940`
  - `initramfs.cpio.gz`：2,891,809 B，sha256 `5d9627e12af0ebefb2588e3f4f32cc14e1c4824d447bd4a99112335117e90e35`
- **刷写（内核已变，boot 与 linux 两个分区都必须刷）**：
  ```
  fastboot flash boot boot-rocknix-v168.img
  fastboot flash linux v168-rocknix-rootfs.simg
  ```
  刷 `linux` 不会清除 `/storage` 用户数据与已存手柄/OTG 配置；旧 `/storage` 上缺的 `InvertButtons=false` 和摇杆映射会在首次开机由 `v168-ui-prefs`（v4）自动补齐。
- **真机验证状态：本版尚未上机验证**（用户当晚不测，设备在刷机前已手动置于休眠充电状态：背光 0、CPU `powersave`、Wi-Fi 省电、USB 角色已手动纠正为 `device` 充电中）。

#### 下次上机验证清单

1. 不插 OTG 只插普通充电线：`cat /sys/class/usb_role/*/role` 应为 `device`、`id_level`=`1`、`force_role`=`auto`，`cat /sys/class/power_supply/battery/status`=`Charging`；
   若人为写 `echo host > /sys/class/usb_role/*/role` 制造漂移，约 3 秒内脚本应自动改回 `device`（`kmsg`/`journalctl -u v168-usb-mode` 有 `role mismatch ... re-assert device` 日志）。
2. 插 OTG 适配器（ID 拉低）：约 1–2 秒内自动切 `host`、`force_role`=`auto`、5V 输出、U 盘/手柄枚举，不弹窗；拔掉 OTG 适配器后自动回 `device` 且 `js0`/残留 `1-1` 被清掉。
3. 设置 →「USB OTG 模式」手动开启：弹 Switch 风格 5V 确认弹窗；开启后插普通设备供电；拔掉 OTG 适配器或 USB 设备（2 秒无换插）自动退出手动模式回 `auto/device`，
   `/run/v168-usb-otg` 变 `0`、`/storage/.config/v168-usb-otg` 变 `0`。
4. 有线手柄：进入 ES 后按物理 A 应为确认、物理 B 应为返回（`/storage/.config/emulationstation/es_settings.cfg` 含 `InvertButtons` `false`）；推左模拟摇杆能移动菜单/底栏高亮。
5. 观察项：重复插拔 OTG 手柄（5–10 次）并试玩按键/摇杆，观察是否仍偶发「显示手柄已连接但 `event` 节点 0 事件」；若再现，用后台 `cat /dev/input/eventX` + `/proc/interrupts` 中 `musb-hdrc` IRQ 计数判断是否为 MUSB host 中断通道问题。

### 11.15 2026-12-30 USB OTG 设置页改安卓式两行单开关 + 修开关图标写死 off 导致反逻辑

#### 用户反馈与实测根因（三个 UX 毛病全部定位）

1. **开关图标是「关」、状态却是「开」，按 A 想打开反而把它关了**（根因在上游 `SwitchComponent.cpp`）：
   - 上游构造函数 `SwitchComponent::SwitchComponent(Window* window, bool state, ...) : mState(state), ...` 里给 `mState` 赋了初值，
     但下面 **`mImage.setImage(menuTheme->Icons.off)` 写死了 off 图标**，不调用 `onStateChanged()` 刷新图片。
   - 真机截图实证：手动 OTG 开着时重进设置页，开关胶囊画成 OFF 图标，下一行却写「当前状态：手动 OTG 模式（输出 5V）」。此时用户按 A，`mState` 从 true 翻成 false，结果把 OTG 关了。
   - 修法：创建 `SwitchComponent`（默认 off）后，**在 `setOnChangedCallback` 绑定之前**先调 `sw->setState(v168OtgManualOn())` 触发 `onStateChanged()` 刷对图标；页面 `update()` 每 200ms 用带 `guard` 的 `setState` 同步后端状态，图标、内部状态、文字三者一致。
2. **「开过一次后，再次进入开关还是关闭的」（开关自己跳回关）**：
   - 根因在后台 `v168-usb-mode.sh` 的 `leave_manual`「自动退出手动模式」规则：手动 OTG 下一旦 `id_level` 0→1 或 udev `remove` 后 2 秒无 `add` 就自动把手册写回 0。
   - 而本机测试的 ShanWan 手柄 USB 连接极不稳定（反复断开/重枚举），后台不断把手柄重连误判为「拔除了设备」，偷偷把用户刚手动打开的 OTG 关成 0，重进页面自然显示关。
   - 修法：**彻底删除 `leave_manual` 自动退出逻辑**。手动模式只能由用户在设置里手动拨关（发 `off` 请求）才会退出；后台在手动模式下只负责把漂移的 `force_role`/角色拉回 host。
3. **「手动关闭，还切不回自动模式」与「二行为什么变三行」**：
   - 关手动开关时脚本确实把 `force_role` 写回了 `auto`、`/run/v168-usb-otg=0`，但原 `auto` 规则是**只要 OTG 适配器还插着（`id_level=0`）`auto` 也是 `host`**，所以页面显示「自动模式：OTG 主机」让用户误以为没切回自动。
   - 旧页面结构有 3 个条目加 1 个分组标题（`addGroup("USB")` + 开关 `addWithDescription` + 状态 `addEntry` + 说明 `addEntry`），所以看着是三行外加小标题。
   - 另有一个时延问题：脚本轮询 1 秒才写状态文件，确认后 1 秒内退出重进会读到旧状态。

#### 新方案：「默认自动识别 + 手动开关」（已与用户确认选型，Android 式单开关直觉）

- **页面只有两行**（`GuiV168OtgPage : public GuiSettings`，去掉 `addGroup` 和所有额外 `addEntry`）：
  - 第 1 行：「USB OTG 模式」开关（`addWithDescription`），描述写：
    「开：主机模式，输出 5V；关：自动识别（插 OTG 适配器自动主机，平时为设备充电）」。
  - 第 2 行：「当前状态」（`addWithLabel` + 右侧青色 `TextComponent`，`update()` 每 200ms 实时刷新），状态文字直白显示当前 USB 事实：
    - 手动开时：`手动主机 · 输出 5V`（若还在切换显示 `手动主机（切换中…）`）；
    - 自动模式（开关关）时：插着 OTG 适配器显示 `自动主机 · OTG 已连接`（即说明仍是主机的原因，拔掉即回设备）；普通线显示 `设备模式 · 可充电`；无设备空闲显示 `自动识别（空闲）`。
- **交互规则**：
  - 开关关 = 自动（`force_role=auto`）：平时为 `device` 充电，插 OTG 适配器（ID 低）内核自动切 `host` 输出 5V，不弹窗。
  - 手动拨开：先复位开关视觉为关并弹出 Switch 5V 确认框（`GuiV168OtgConfirm`，默认焦点取消）；点「开启」才写 `/run/v168-usb-otg-req = on`（点取消/点外部不写），随后开关在 200ms 内同步显示为开（图标同步）。
  - 手动拨回关：直接写 `/run/v168-usb-otg-req = off`（不弹窗），后台 0.2 秒内执行 `force_role=auto` 并清理 host 残留的 `usb` 设备节点。
- **后端 `v168-usb-mode.sh` 同步修改**：
  - 轮询间隔从 1 秒改为 **`0.2` 秒**，请求秒级内响应；
  - `/run/v168-usb-otg` 与 `/storage/.config/v168-usb-otg` 改用 **`tmp` 文件 + `mv -f` 原子替换**，ES 永不读到半截空文件；
  - ES 侧 `v168OtgManualOn()` 在请求文件 `/run/v168-usb-otg-req` 尚未被消费时优先读请求值，刚点完立刻重进也不闪旧值；
  - auto 模式保留上一版的防漂移自纠（`id_level` 对应期望角色与实际角色连续约 3 秒不一致写角色开关；`force_role` 漂移恢复 `auto`）。

#### 编译、CI 全绿产物与刷机（未真机刷机验证）

- **ES 二进制**：`build-es-custom` run **`52569432649`**（`es-custom` 分支提交 `7b3d154`）全绿；
  补丁只改动 `GuiV168Otg.cpp`（其余 14 个补丁段含咪咕、手柄检测页与 `es-custom` 上一版逐字节一致已校验）。
  新 `emulationstation` **10,494,064 B**，sha256 `e2c894c50e1b36569ab51430aca0b3b646f55d76ddff00ebefd048d286d66190`，已进 `rocknix/prebuilt/emulationstation` 并更新 `PATCHED_ES_SHA256`。
- **后端脚本离线沙箱测试通过**：手动 `on` 后模拟多轮 USB `remove` 与 `id_level` 反复变化 5 秒，开关始终保持 `1`（`CFG=1`、`force_role=host`）不偷关；重启脚本按 `CFG` 恢复 `1`；发 `off` 后 `state=0`、`CFG=0`、`force_role=auto`。
- **整包 CI**：`rocknix` run **`52570287790`**（v168-ci 提交 `54df0e2`，内核 `f0449f22d`）**completed / success**，全部自检 OK。
  artifact `v168-rocknix` ID **`18166713099`**（`https://github.com/kesry-mobile/v168-ci/actions/runs/52570287790/artifacts/18166713099`）：
  - `boot-rocknix-v168.img`：**10,936,320 B**，sha256 `247d72d971a08ba04ae44e4de8f04a749d5d2b095d0d5c429a4db7298a6cb7fa`
  - `v168-rocknix-rootfs.simg`：**2,250,844,144 B**，sha256 `32069ed2b4b4c86a4262d8c2c7985d95f68930f763752910fc000f55c09acbe9`
  - `SYSTEM`：2,231,144,448 B，sha256 `970f5aa48ce9240cf0996da46cc3843babf09c9bfd2ee4f28aece23127ac9b14`
  - `initramfs.cpio.gz`：2,891,809 B，sha256 `5d9627e12af0ebefb2588e3f4f32cc14e1c4824d447bd4a99112335117e90e35`
- **刷写（内核与 11.14 相比未变，但相对用户当前机器旧内核 `ab4eaf8d2` 已变，建议 boot 与 linux 一起刷；不清 `/storage`）**：
  ```
  fastboot flash boot boot-rocknix-v168.img
  fastboot flash linux v168-rocknix-rootfs.simg
  ```
- **上机验收点（当前未刷机验证）**：① 手动开启确认后重进页面开关为开（亮青 ON 图标）且不被手柄 USB 重连偷关；② 手动关闭后 `force_role` 立刻回 `auto`、`/run/v168-usb-otg` 为 0，页面状态如实显示当前角色及原因；③ 页面只有两行（开关行 + 实时状态行）；④ 插 OTG 适配器自动主机、拔适配器回设备充电、插普通充电线 3 秒内若卡 host 自动拉回 device。

#### 附：ShanWan Q34 有线手柄「枚举成功但输入无反应」最新排障记录（仍未解决）

- 进一步硬核证据：
  - 直接通过 `/dev/mem` 单字节读取（避开宽拷贝总线突发）读 MUSB 硬件 RxEP7 寄存器：`RXMAXP=32`、`RXFUNCADDR=3`（与 `devnum=3` 一致）、`RXTYPE=0xb1`（全速中断、端点 1）、`RXINTERVAL=1`、`RXCSR=0x1020`（`REQPKT=1` 主机在请求 IN 包），`PKTRDY=0`、`RXCOUNT=0`、无 STALL/无错误位，`/proc/interrupts` 中 `musb-hdrc` IRQ 计数 0 增长。L1 中断掩码 `USB_L1INTM=0xf` 正常使能。
  - NCP1854 芯片寄存器 `CTRL1=0x35`：`OTG_EN=1`（bit5）、`CHG_EN=0`（bit6）——5V OTG 升压芯片侧确实开着。
  - 逐项排除上层软件：停掉 ES 后用 `evtest` 独占读 `event3` 仍 0 事件；`migupad` 1P/2P 未绑定、未创建任何 uinput 手柄（`/proc/bus/input/devices` 只有 4 个原生节点）、未打开任何输入设备或 `/dev/uinput`；无 `EVIOCGRAB` 拦截（`evtest` 直读内核也收不到）。
  - 结论：**手机 USB 主机硬件与 `xpad` 链路都处于正常收发姿态，但手柄在端点 0x81 上对所有 IN 请求回 NAK（不吐报告）**。同线同手柄在 Windows PC（`gmpadtest.com`）完全正常（灯闪为充电指示）。
- 下一步推荐：① 用普通 USB 键盘/鼠标（中断 HID）与 U 盘（bulk）在同 OTG 口对比，二分定位是 MUSB 中断通路通病还是 ShanWan 对 `xpad` 初始化/全速中断调度的兼容问题；② 需要时用 CI 打开 `CONFIG_USB_MON` 或试编 `xpad` 初始化补丁对比 PC 初始化序列。注意此前教训：**切勿在运行系统里 unbind `musb-mtk` 平台驱动 `11200000.usb`**（会卡 `device_driver_attach` 锁并让关机卡在 NCP1854 `post-OTG converge`，只能长按电源强制关机再开）。


### 11.16 2026-12-30 Switch 原生 UI 全面重构（大封面软件首页、5×2 封面网格列表、宽松菜单与触屏交互）

**状态：ES 编译 CI 全绿、定制二进制与主题/迁移脚本已更新；刷机真机截图复测待做（构建时手机不在线）。**

#### 11.16.1 为什么重构（旧 UI 的实际痛点）

对着 `es-custom` 旧补丁（`7b3d154`）和 New-Switch2 主题源码逐项核对，旧界面“不像 Switch 又不好用”的根因不是素材不够，而是结构问题：

1. **首页卡片太小、信息太碎**：C++ `renderSwitchHome` 画的是 `0.165W×0.28H`（约 211×201）深灰方卡，里面再放一张等宽高小图标，卡片下面再塞两行文字标签；而游戏/合集分组各自“前 4 个 + 更多”且**全局不去重**，一个游戏在多个合集里会在首页出现多次。
2. **底栏图标悬在中间**：7 个带永久文字标签的大圆图标放在 `0.76H`，上下与卡片标签挤在一起；首页又返回空 `getHelpPrompts()`，手柄用户看不到当前可按的键，触摸用户也没有可点的底部动作条。
3. **进列表就掉回纯文字表**：`ViewController::getGameListView` 里无条件 `viewPreference = "basic"`，所有机种/合集/收藏夹都只能用 `BasicGameListView` 的文字列表；而 `BasicGameListView` 的列表元素名是 `gamelist`，主题 `common.xml` 里写的却是 `textlist`，连选中框配色都没吃到。
4. **菜单拥挤且中英文字体不一**：菜单项字体用 Nunito（无汉字）配中文回退字体，基线与字重不一致；行高只有文字自身高度（约 30px），间距局促；标题与多行标签强制 `toUpper`；全屏菜单边距只有 3%。
5. **触屏缺操作入口**：自绘首页按 Y 只进搜索、没有打开 `GuiGameOptions`（收藏、刮削、元数据等）的入口，也没有长按或选项按钮；游戏网格若直接复用 Batocera XML `grid` 视图又会踩 `SIGSEGV`（第 141 条已定位是 Batocera `gridtile` 类型与 ROCKNIX ES 不匹配）。

#### 11.16.2 新 Switch 首页（定制 ES `SystemView`）

只在主题 `system` 视图含 `swbar1` 标记（New-Switch2 自带）时开启 `mSwitchHome`；切到 Alekfull-NX 等其它主题自动走原 ES 轮播。

| 区域 | 设计规格（1280×720 下的值） |
| --- | --- |
| 背景与顶栏 | 主题静态 extra 白名单渲染：`s2-bg`（Switch 深灰 `#2E2E30`→`#28282A` 微渐变）、`s2-avatar-ring`、`s2-avatar`（左上头像+青圈）、`s2-username`、右上角 `s2-status`（时钟 / Wi-Fi / 电量文字与图标，Noto CJK 字体）。白名单之外的静态 extra 一律不画，杜绝串元素 |
| 软件封面横排 | 大正方形圆角封面 `S = 0.335H ≈ 241px`，间距 `0.022W ≈ 28px`，左锚点 `baseX = 0.052W`、行顶 `rowY = 0.215H`；封面用 `ImageComponent::setMinSize(S,S)` 居中裁剪铺满方形 + `setRoundCorners(0.08)`，不再拉伸变形或缩在灰卡里 |
| 选中态 | 选中封面放大到 `1.06×S` 并叠加 `tile-frame.png` 青色（`#00C3E3`）圆角描边框；`mRowScroll` 对 `mHomeCursor` 做平滑插值横滑（左边界到第 1 个后不再负偏移），十字键/摇杆左右在两端停住不跳绕 |
| 标题与副标题 | 不再在每张卡片下写名字，只在横排下方左对齐显示当前项：标题（28px 白）在 `0.595H`，副标题（19px 灰）在 `0.655H`（机种/合集名 + 已收藏标记；「更多」项显示合集总款数）；聚焦底栏时改显示“快捷功能 + 对应功能名” |
| 底部 7 圆图标快捷栏 | Switch 风格的**右下对齐**圆图标（收藏红心与 Wi-Fi / 手柄 / 搜索 / 工具 / 设置 / 电源白单色图标）：圆心 y=`0.79H`、直径 `0.05W=64px`、间距 `0.074W`、最右圆心 `0.945W`；选中圈 `#00C3E3`，左下空白处（`0.052W`）在聚焦底栏时显示当前功能名（收藏夹 / Wi-Fi 网络 / …） |
| 底部帮助栏 | 底部分隔线在 `0.875H`，原生 `HelpComponent` 提示在 `0.935H`（字号 `0.027`≈19px，Noto CJK，含 A 启动/进入、X 选项、Y 搜索、START 菜单等）；提示项本身可触摸点击 |

**内容排序与去重规则**（`buildSwitchHome`）：

- 数据源不变：非工具类真实游戏系统（排除 `tools`/`music`/`musicplayer`/`imageviewer`/`screenshots`/`videos`/`pico-8`）+ 启用的非收藏合集（排除 `favorites`、`all`），避免搜索用的 `all` 合集让游戏重复。
- 新增**全局按 `getFullPath()` 去重**（同一游戏跨系统与多个合集只在首页出现一次）。
- 每组内部按**最后游玩时间倒序**（`MetaDataId::LastPlayed` 字符串 ISO 时间戳非空优先，其次名称）排列；各分组按组内最近游玩时间排组序——常玩的游戏自动排在首页左边。
- 每组 `>6` 款时显示前 5 个 + 1 个「更多」卡片（合集/系统图标 + 下方“更多”字样），`≤6` 款全显示。

**手柄与触屏交互**：

| 操作 | 手柄 / 键盘 | 触屏 |
| --- | --- | --- |
| 移动选中 | 十字键/左摇杆左右切封面（到端点停住），下进底栏、上进封面 | 点未选中的封面：选中并平滑滚到该项 |
| 启动游戏 / 进入合集 | 选中后按 A（`BUTTON_OK`） | **再点一次已选中的封面**即启动/进入（防误触直接进游戏） |
| 横向翻找 | 左右连续移动 | **在封面排左右滑动**（位移 >60px 触发，按位移换算步数） |
| 游戏选项（收藏/刮削/元数据） | 按 **X** | **长按封面 550ms**，或点底部 `X 选项` 帮助提示（打开 `GuiGameOptions`） |
| 快捷搜索 | 按 **Y** 或底栏「搜索」 | 点底部 `Y 搜索` 提示或底栏「搜索」 |
| 底栏 7 快捷项 | 下进底栏 → 左右切（循环）→ A 执行；上或 B 回封面排 | **点底栏圆图标一次直接执行**（保留快捷入口一步直达） |

触摸状态全部在 `onMouseClick` 按下/抬起配对与 `onMouseMove`/`update` 里闭环，打开菜单或离开首页（`onHide`）即清掉按下标记，不会残留长按误触发。

#### 11.16.3 新 Switch 游戏网格列表（`BasicGameListView` Switch 模式）

不改用 Batocera 的 XML `grid` 视图（保持对 `gridtile`/`DetailedContainer` 的零依赖，彻底规避第 141 条那类 `SIGSEGV`），而是在 `BasicGameListView` 里加 `mSwitchGrid` 模式：**数据与光标模型仍复用原 `mList`**（所以 `launchSelectedGame`、`moveToFolder`、`goBack`、`setCursor`、`repopulate`、收藏过滤等原生逻辑全部照旧工作），绘制与方向输入由我们自己接管（`render`/`input`/`hitTest`/`onMouseClick` 覆写，自绘时隐藏 `mList` 及原生 header/背景子项）。非 Switch 主题时 `mSwitchGrid=false`，完全走原 `BasicGameListView` 分支；`ViewController` 也只在 Switch 主题（`swbar1` 标记或 `ThemeSet=New-Switch2`）下强制 `basic` 承载自绘网格，**其它主题不再被强制 `basic`**。

- **布局**：5 列 × 2 行共 10 个一屏；单格方形 `S = 0.265H ≈ 191px`，列间距 `0.02W`、行间距 `0.038H ≈ 27px`（保证选中放大 1.06× 加描边框后与上下相邻行仍有 ≥13px 空隙）。网格水平居中（左右边距约 112px），首行顶 `0.135H`。
- **顶部栏**：左 `0.055W` 显示当前机种/合集或所在子文件夹名（28px 白），右侧依次是“共 N 款”（右对齐到 `0.78W`）与页码控件 `<` / `1 / N` / `>` 三个胶囊（位于 `0.80W`~`0.95W`）。
- **格子内容**：有封面的游戏用方形铺满居中裁剪圆角封面；无封面游戏、文件夹、空列表占位项在圆角深色卡片内居中显示名称（不堆一排重复手柄图标）；收藏游戏右上角小红心；选中格青色 `tile-frame.png` 描边框。
- **底部信息栏与帮助提示**：`0.745H` 当前项完整显示名（`mList.getSelectedName()`，与排序名一致），`0.805H` 副标题（机种名 / “文件夹 · 按确定进入” / 收藏与类型标签）；分隔线 `0.875H` 下是原生可触摸帮助提示（`A 启动/打开`、`X 选项`（游戏项）、`Y 搜索`、`B 返回`，加 `START 菜单`）。

| 操作 | 手柄 | 触屏 |
| --- | --- | --- |
| 网格内移动 | 十字键/摇杆上下左右（5 列连续索引，跨页自动跟随光标所在页 `ci/10`，`mList.setCursorIndex` 同步） | 点任意格子选中它 |
| 翻页 | LB / RB（`leftshoulder`/`rightshoulder`）整页翻（保持列位置）；方向键越过页边界也会自动换页 | 点顶部 `<` / `>` 翻页按钮（命中区域含外扩热区） |
| 启动 / 进文件夹 | A（`launchSelectedGame`，文件夹自动进目录） | 再点一次已选中格子 |
| 游戏选项 | X（`GameOptionsAtNorth` 默认 true）或底部 X 提示；长按 A 仍可走原生存档/选项 | 长按格子 550ms，或点底部 `X 选项` |
| 搜索 / 返回 | Y 搜索（弹屏幕键盘 `UseOSK=true`）/ B 返回 | 底部 `Y 搜索` / `B 返回` 提示（可点击） |

`HelpComponent::hitTest` 把底部帮助提示行的触摸热区垂直方向扩到最小 64px 高（对应我们的布局约 641~705px，严格落在 `0.875H=630px` 分隔线以下，不会抢封面或圆图标的点击），且 `Window::processMouseButton` 逆序处理命中列表使 `mHelp` 先于自绘视图拿到点击。

#### 11.16.4 设置菜单与主题视觉统一

- **`MenuComponent`（仅 `FullScreenMenu=true` 分支改样式）**：标题与多行/标签项不再强制 `toUpper`；标题左对齐（`mGrid` 左右边距从 3% 调到 4.5%，标题左内边距 18px 与列表内容起点对齐）；底部按钮行高度多留 14px。非全屏模式行为完全不变。
- **`ComponentList`**：全屏菜单下可选项行高在原文字高度上额外加 `0.032H`（约 +23px，总高约 54px），上下内边距 32px；选中条改为左右内缩 6px 的柔和青底（`#00C3E338`）并在左端画 4px 青色竖条，右侧开关/选项列表/箭头仍自动右对齐。
- **主题 XML（`themes/New-Switch2`）**：
  - `_inc/components/common.xml`：`menutitle`（`0.044`）、`menutext`（`0.033`）、`menugroup`（`0.028`）、`menutextsmall`/`menufooter`（`0.026`/`0.025`）、`helpsystem` 与 `s2-username`/`s2-battery-text`/`s2-clock` 的 `fontPath` **全部改为 `/usr/share/fonts/truetype/noto-cjk/NotoSansCJKsc-Regular.otf`**（中英与数字同字族，消除 Nunito+中文回退混排的字重/基线差）。`textlist` 修正元素名为 `gamelist` 并用其支持的 `primaryColor`/`selectorColor` 属性。菜单背景用 `${menuBgColor}`、文字用 `${textColor}` 跟随深浅色变量。
  - `_inc/config/colors.xml`：深色背景改 Switch 灰 `2E2E30`/`28282A`、卡片 `3A3B40`、次级字 `B4B7BF`、菜单底 `2B2C30`；默认主题强调色子集 `turquesa`（默认第一档）值改为 Switch 蓝青 **`00C3E3`**。
  - `_inc/components/system.xml`：精简为 `swbar1` 标记、`logo`/`logoText`、隐藏的 `systemcarousel` 等基础元素，删除 `s2-sc*` 等 `extra="static"` 快捷键元素，保证首页只有 C++ 自绘 + 白名单顶栏/背景。
  - 定制页 `GuiV168Otg` / `GuiV168Migu` / `GuiV168PadTest` 与电源菜单的青色强调色统一由 `00E5CC` 改为 `00C3E3`。

#### 11.16.5 打包默认配置、升级迁移与自检

- `build-rootfs.sh`：默认 `GamelistViewStyle="basic"`（承载 Switch 自绘网格），新增 `ShowHelpPrompts=true`；`sed` 清理旧键列表补上 `GamelistViewStyle` 与 `ShowHelpPrompts`，避免官方 `es_settings.cfg` 已带同名键时产生重复 XML 项。`switch_theme_ok` 自检新增 `swbar1` 标记与 `NotoSansCJKsc-Regular.otf` 引用断言。`PATCHED_ES_SHA256` 更新为本版二进制哈希。
- **`v168-ui-prefs` v5（给只刷 rootfs、保留旧 `/storage` 的用户）**：标记文件升级为 `/storage/.cache/.v168-ui-prefs-v5`，首次开机一次性把 `ThemeSet=New-Switch2`、`GamelistViewStyle=basic`、`FullScreenMenu=true`、`ShowHelpPrompts=true`、`EnableSounds=true`、`InvertButtons=false` 写进 `/storage/.config/emulationstation/es_settings.cfg`（同名键原地替换不重复插入），并执行原有 `leftanalog` 摇杆映射补齐与 ShanWan `...11010000` 映射块补齐；成功后清理 v2~v4 旧标记。之后用户手动改设置不再被覆盖。

#### 11.16.6 定制 ES 二进制与构建记录

- 源码基线与 CMake 参数同 11.1（上游 `dbeda55f43e124463ee61246563dfdfa67a87423` + `es-custom/systemview.patch`；本机按仓库硬规则不在本地编译，补丁在本地用上游基线 `git diff` 生成并在干净上游树上 `git apply --check` 通过后推送）。
- `es-custom` 分支提交链：`490941a`（首次推送，编译时 `BasicGameListView` 一处 `mCursorStack.top()` 误写为 `FolderData*` 报错，`mCursorStack` 实为 `std::stack<FileData*>`）→ `fafd738`（网格行距微调，CI 被并发取消）→ `d918ed3`（修为 `FileData*`，run `52669747131` 全绿，哈希 `b54cec34…`）→ **`16c9c22`**（补上电源菜单与软休眠开/关、唤醒时同步刷新底部帮助提示，避免电源遮罩上残留旧提示或被误点；`build-es-custom` **run `52670833481` 全绿**，全部编译目标链接完成）。
- 新二进制：`rocknix/prebuilt/emulationstation`，**10,494,000 B**，sha256 **`9fadd5179afa55b4cfc4cec44d500cc322758bd194643054d665d5e218502233`**（与 CI `out-bin/sha256.txt` 一致；`ldd` 依赖与上一版相同，无新增外部库）。
#### 11.16.7 CI 镜像产物（全绿）

- **`rocknix` 工作流 run `52671508540`**（v168-ci 提交 `5ef8698`）completed/success，内核 `v168-rocknix-7.0.10` 未变；所有 `build-rootfs.sh` 自检（含新加的 `swbar1` / Noto 字体引用断言、`es_settings.cfg` XML 解析校验、ES 强 SHA256 断言）全部通过。
- Artifact `v168-rocknix`：**ID `18207843128`**（`https://github.com/kesry-mobile/v168-ci/actions/runs/52671508540/artifacts/18207843128`）：
  - `v168-rocknix-rootfs.simg`：**2,250,868,720 B**，sha256 `1c21814f49d134da9646bce76c340535c6f80502a8a53ce8f3a1a9f22b31a070`
  - `boot-rocknix-v168.img`：10,936,320 B，sha256 `f34a83335282ee8b049c2e6d0cdb877dde66f8853e391496cd77b4d89df34745`
  - `SYSTEM`（squashfs）：2,231,169,024 B，sha256 `6dad9c44b554aea02531f3b391c95512177f72ab3105a92815903b28a5bec06c`
  - `initramfs.cpio.gz`：2,891,809 B，sha256 `5d9627e12af0ebefb2588e3f4f32cc14e1c4824d447bd4a99112335117e90e35`
- **本次 UI 重构只改用户态与主题，内核/initramfs 未变**：从上一版更新只需 `fastboot flash linux v168-rocknix-rootfs.simg`（旧 `boot` 可沿用，也可同刷 `boot-rocknix-v168.img`）。注意：刷 `linux` 分区会盖掉该分区上的 Debian（ROCKNIX 线与 Debian 线共用 `linux` 分区）。

#### 11.16.8 刷机与真机验收清单（待上机）

本次未改内核与 initramfs，**只刷 `linux` 分区 rootfs 即可**（不清 `/storage`）：

```
fastboot flash linux v168-rocknix-rootfs.simg
```

开机后建议逐项核对：

1. **首页默认生效**：无旧用户设置的新用户直接进 New-Switch2 大封面首页；老用户第一次开机会跑 `v168-ui-prefs` v5（可查 `/storage/.cache/.v168-ui-prefs-v5` 存在、`es_settings.cfg` 只有一份 `ThemeSet` 且为 `New-Switch2`）。顶栏头像/时间/Wi-Fi/电量无重叠、无多余主题元素。
2. **首页手柄操作**：左右摇杆/十字键移动时封面平滑横滑、选中框为青色细描边，两端不跳绕；按 X 打开游戏选项（收藏切换后回首页卡片右上角红心/副标题刷新）；按 Y 弹屏幕键盘搜索；按下进右下 7 圆图标栏、上/B 回封面排、START 弹主菜单。
3. **首页触屏操作**：点第一张未选中封面只选中，再点一次才启动；横向滑动封面排可翻找；长按游戏封面约 0.55 秒弹 `GuiGameOptions` 且松手不会误启动；点底部帮助提示文字（如 X 选项、Y 搜索）能触发对应动作；点右下 7 个圆图标一次直达对应功能（含电源菜单，按 B/点外部关闭）。
4. **游戏网格列表**：进入“更多”/收藏夹/工具列表显示 5×2 方形封面网格；顶栏合集名、总数、页码与 `<`/`>` 位置正常；LB/RB 与触屏 `<`/`>` 翻页正常；跨页按方向键自动换页；长按格子弹选项；按 B 干净回首页（不出现旧的黑屏重启或落到屏幕外）。
5. **菜单视觉与自定义页**：主菜单/设置页行距宽松、文字中英统一 Noto 字体、无全大写、左侧青色竖条选中；「USB OTG 模式」页开关与状态行正常、5V 确认弹窗为统一青蓝色；「咪咕手柄」「手柄检测」页功能不回退。
6. **切主题兼容**：在「UI 设置 > 主题」切到 Alekfull-NX，首页回到主题轮播、列表用主题自身视图（不被强制 `basic`），再切回 New-Switch2 恢复正常。

### 11.17 2026-12-31 Switch HOS 深浅双配色与交互定稿（对标官方布局实测、纯触屏无手柄退出、热挂载真机验收）

#### 11.17.1 参考依据：拉取 Switch HOS 原版布局参考图实测坐标

为避免“凭感觉画 Switch”，先从 GitHub 的 `ThemezerNX/Layouts`（任天堂 Switch 系统布局编辑器仓库）拉取 **Switch 官方默认布局** 1280×720 覆盖参考图并在本地逐像素测量（参考图只放本地临时目录用于比对，不入库）：
- **HOME（`ResidentMenu` 深/浅色）**：软件卡片宽约 256px、横向 pitch 270px（卡间隙约 14px）、首卡左锚 x≈100、行顶 y≈190（0.264H）；选中青框紧贴选中图标（x=95..374、y=182..460），**选中软件标题在封面排上方居中显示、青色**（实测文字块中心 x≈234.5 等于首卡中心，y≈154..170）；右上时间/Wi-Fi/电量同行；底栏圆图标直径约 68~70px、间距约 90px、排布偏左居中（首个圆心 x≈280 而非贴最右），底部细线 **y=647（0.899H）**，左下有小主机轮廓图标，右下提示为简洁的 **`[+] 选项` / `[A] 开始`**。
- **设置（`Set` 深/浅色）**：纯文字分类行（无行首图标），选中项为**青色描边圆角卡 + 框内左侧竖向青色指示条 + 青色主文字**，右侧 chevron 箭头右对齐，底部 `返回` 按钮，底栏提示 **`[B] 返回` 在前、`[A] 确定` 在后**。
- **所有软件（`Flaunch` 深/浅色）**：左上标题 + y≈87 顶部细线，底部细线 + 右下 **`[+] 选项` `[B] 返回` `[A] 开始`** 顺序提示。

#### 11.17.2 本轮 HOS 收敛改动（去掉 Switch 没有的多余杂项，V168 特有功能按 HOS 风格整合）

1. **首页软件排与空状态兜底（`SystemView`）**：
   - 去掉 Switch 没有的一组多个重复「更多」卡（旧 `showCount=5` + 每组塞一张 `addTile("更多")` 逻辑彻底移除，源码断言 0 处 `addTile("更多")`），改为**一条全局去重、最近游玩（LastPlayed）优先排序的软件排**（最多排 18 款避免长列表卡顿），排末尾只放**一张**干净的「所有游戏」磁贴（白底/浅卡文字「所有游戏」，副标题显示总数，点击进入全库 5×2 网格）。
   - 无可展开游戏时（例如删掉临时测试 ROM 后本机无用户 ROM 时）显示 **6 个彩色 Switch 应用磁贴**（所有游戏、工具与 Port、Wi-Fi、手柄与蓝牙、快速搜索、系统设置，圆角彩色方块内居中大号白色图标），首页永不空屏。
   - 坐标按官方实测参数对齐：卡片 `0.356H`（≈256px），pitch 加 `0.0109W`（≈270px），左锚 `0.078W`（≈100px），行顶 `0.264H`；选中框用新小圆角九宫格 `hos-sq-frame.png`（64×64、R=10、4px 描边，cornerSize 12），封面圆角 `0.032`、封面底用 `hos-sq-card.png`；**选中标题改青色居中放在选中封面上方**（`y=0.198H`），取消行下方白色标题/副标题杂行。
   - 左上头像改为**无灰圈纯色圆头像**（白名单去掉 `s2-avatar-ring`、`s2-username`），顶栏只渲染 `s2-bg`、`s2-avatar`、`s2-status` 三个静态元素；右上 `s2-status` 用横排 `stackpanel` 装时钟、Wi-Fi、电量文字与**横向圆角电池 SVG**（6 个新横向素材 `battery-icon-{0,25,50,75,100,charging}.svg`；此前独立顶层 `batteryIcon`/`networkIcon` 会触发 ES 类型不匹配警告不绘制，放回 `stackpanel` 子项后正常且无警告）。底部圆图标直径 `0.095H`、间距 `0.0703125W`（≈90px）、从 `0.225W` 起偏左排布；底部细线统一到 `0.899H`（647px），右下提示收敛为官方 HOME 的 `+ 选项`、`A 开始`（栏聚焦时 `B 返回`、`A 打开`）。
2. **5×2 封面网格（`BasicGameListView` 的 `mSwitchGrid`）**：保留 `mList` 数据模型（避开 Batocera XML grid 崩溃）；卡片 `0.255H`、行首 `0.155H`，加顶部细线（`0.122H`≈88px，对齐官方 Flaunch y≈87）与底部**单条**细线（修掉 y≈631 与 y≈647 双横线重叠，统一 `mGridFooterLine` 到 `0.899H`）；选中信息标题/副标题位置微调（`0.752H` / `0.808H`）；右下提示固定为官方 All Software 顺序 **`+ 选项` `B 返回` `A 启动/打开`**。
3. **设置菜单（`MenuComponent` / `ComponentList`）**：Switch 模式下 `addMenuIcon` 不再往行首加杂图标（纯文字行贴合官方 `Set`）；选中卡为青框九宫格圆角卡 + **框内左侧竖向青色小指示条**（`sx+6`、宽 3.5px），左侧文本整体平移 +20px（选中/未选中同步平移不跳动，文字不再贴竖条）；主文字选中青色、副标题/说明文字保持 `SwitchUI::textSub()` 灰字不抢焦点；底部「返回」按钮行下移避让已修，不再出现「退出」行被遮住。
4. **圆角弹窗与屏幕键盘（`GuiMsgBox` / `GuiV168OtgConfirm` / `GuiTextEditPopupKeyboard`）**：
   - 弹窗统一 `NinePatchComponent` + `hos-card.png`（`cornerSize(20,20)` 或按钮 `14,14`，直接 `setSize`/`setPosition` 不用 `fitTo`）：白卡（浅）/深灰卡（深）、居中文本、等宽圆角按钮（焦点实心 `#00C3E3` 深字、未聚焦柔和灰），点外/取消可关闭；OTG 5V 确认弹窗（仅改代码样式，测试未开启 OTG）同步改九宫格与 HOS 配色。
   - OSK 底色原先误把 `hos-card.png` 圆角素材设 `cornerSize(0,0)` 拉成满屏，导致**屏幕键盘四个角出现黑色月牙弧纹**——改为 1×1 纯色 `pixel.png` 平铺 + `SwitchUI::bg()`（纯平到屏幕四边、无角纹），底部行高与边距保持正常留白；浅色 OSK 顶部输入框原先还是黑底条，给 `TextEditComponent` 增加 `setBoxSprite(path, center, edge, corner)`（并新增私有 `applyCustomBox()` 保证 focus gain/loss/size 重绘后不被主题默认黑框覆盖），浅色用白圆角输入卡、深色用 `#3A3B40` 深灰输入卡。
5. **深/浅 HOS 共用色板与帮助提示颜色统一（`SwitchTheme.h` / `Window` / `HelpComponent`）**：`SwitchUI::active()` 判 `ThemeSet=="New-Switch2"`，`SwitchUI::light()` 读 `subset.color-scheme=="light"`，与「用户界面设置 → 主题配置 → 配色方案」存储键完全同步。帮助提示 `Window::setHelpPrompts` 在 Switch 模式下统一把 `HelpStyle` 的 `textColor`、`iconColor` 设为 `SwitchUI::text()` 并关文字发光（修掉浅色网格底部提示变成白字浅底看不见的问题）；`HelpComponent::getIconTexture` 支持 `"+"` 键读取主题 `plus-badge.svg`（白色圆底 evenodd 镂空加号徽章，图标统一 tint 后在浅底呈深色圆徽章、深底呈浅色圆徽章）；`ViewController` 在 Switch 模式下不再额外追加 `start 菜单` 提示；`Window` 提示排序 `+`/`start` 最左、B 在 A 前、A 最右。
6. **电源菜单双配色与纯触屏关闭**：首页自绘 Switch 电源菜单（重启桌面 / 重启 / 休眠 / 关机，默认光标停「休眠」，重启与关机需二次确认）背景、标题、圆底、图标、标签、提示文字全部改走 `SwitchUI` 色板（浅色白/浅底深字灰圆图标、深色深底浅字），点菜单空白处或按 B 即可纯触屏关闭（实测关机/重启按钮未点击）。修复从底栏圆图标进页面再返回首页后底栏残留 `mBarFocus` 焦点环的问题：`activateSwitchBar` 入口先清 `mBarFocus=false`，返回首页焦点正常落回软件排封面。
7. **V168 特有页面按 HOS 风格整合与“无手柄也能退出”（本次用户重点要求）**：
   - **咪咕手柄页（`GuiV168Migu`）**：原先无触屏返回按钮、主/子页面行列表也无返回行，纯触屏用户在子页面根本退不出。现补齐双保险：① 右上角统一 Switch 圆角「返回」触控按钮（`mBackBg`/`mBackTxt` NinePatch 卡片，独立 `mBackRect` 命中）；② 主页面和子页面 `rebuildRows` 末尾都追加一行「返回」（返回/退出主页）；抽出 `goBack()`（子页回咪咕主页、主页 `closeSelf()`）与手柄 B 共用；行背景/青框改 NinePatch `hos-card`/`hos-frame`，背景/标题/副标题/正文/提示全接 `SwitchUI` 双配色，字体改 Noto CJK。底部说明改为明确指引「点选项目执行 · 点右上『返回』或列表底部『返回』退出」。
   - **手柄检测页（`GuiV168PadTest`）**：保留并放大右上角「返回」触控热区（`W*0.82, H*0.042`，宽 `0.13W` 高 `0.072H`），`mBackBg` 换九宫格 `hos-card.png` 不再拉伸变形，背景改中性 Switch 深色 `#2D2D2D` 与深色 HOS 一致。页面逻辑上吞掉手柄 B 只点亮示意图防误退，退出用**右上「返回」触屏按钮**或 `BACK+START`（无手柄纯触屏退出实测通过）。
   - **USB OTG 设置页（`GuiV168OtgPage`）**：本身是 `GuiSettings`（底部有「返回」按钮），实测点行进入（底部「返回」触屏退出）纯触屏可达且 OTG 状态全程未变。遵守用户约束**除 host 开启外其它都点测**：测试只打开页面截图、点底部「返回」，绝不拨动开关或确认 5V 弹窗，前后校验 `force_role=auto`、`/run/v168-usb-otg=0`、USB `role=device` 完全未变。
8. **软休眠唤醒全局兜底（窗口层三入口）**：之前 OSK/设置页等弹窗盖着时模拟休眠按键盘唤不醒，且文本框多打了一个字母。根因有二：① Wayland 文本输入模式下按键走 `text-input` 协议产生 `SDL_TEXTINPUT` 而不产生 `SDL_KEYDOWN`，只挂在 `Window::input` 的钩子收不到；② `Window::textInput` 不受原 `input` 钩子保护。现在 `Window::input`、`Window::textInput`、`Window::processMouseButton` **三条入口**统一检查 `access("/tmp/v168-sleep-on", F_OK) == 0`（POSIX `access()` 直检标记文件、不额外叠主题判断），命中时调用 `v168WindowSoftSleepWakeNow()`：删除标记、按 `/tmp/v168-sleep-bright`（默认 8）恢复背光、从 `/tmp/v168-cpu-gov` 恢复 CPU governor（无效回退 `ondemand`）并清理该文件、执行 `iw dev wlan0 set power_save off`、取消屏保并清零空闲时间；且唤醒时**直接消费/吞掉本次唤醒键（以及尾随的文本输入和鼠标松开事件）**，所以只会亮屏不会在 OSK 里多打字、也不会在菜单里误点一下。加了 `LOG(LogWarning)` 标记，真机通过「背光 0→8、标记消失、CPU governor powersave→ondemand、框内无多字」硬指标铁证确认执行。

#### 11.17.3 真机热挂载测试与排障经验（全程未重启手机、未开启 USB host/OTG 输出、夜间全程静音）

- **热挂载方法**：只软重启 `essway.service`（界面服务，不重启手机）+ 临时 `mount --bind` 覆盖 `/usr/bin/emulationstation`，主题替换 `/storage/.config/emulationstation/themes/New-Switch2`。测试脚本用 uinput 虚拟鼠标绝对坐标点击/滑动（测试结束后已全部从手机 `/tmp` 删除）。
- **排障教训（重要，后续复用）**：
  1. **同分区 bind-mount 导致 `mountpoint` 判断失灵**：手机上 `/storage` 与 `/usr` 同在 ext4 分区 `/dev/mmcblk0p24` 上，`mountpoint -q` 用“与父目录 st_dev 不同”判断挂载点，同分区文件 bind 过来 st_dev 相同 → `mountpoint` 返回假，`while mountpoint -q; do umount` 一次都不卸，结果叠了 9 层 bind！**正确做法**：按 `/proc/mounts` 判断目标挂载点是否存在，循环 `umount -l`（惰性分离，忙碌句柄不阻塞）直到计数为 0，再挂**单层**新文件并校验 sha。
  2. **tmpfs 写满截断二进制造成假段错误**：本地 `/tmp` 是 256MB tmpfs，某次下载解压时 `ENOSPC` 抛错留下一个少 266KB 的半截二进制（10,358,784 B vs 真包 10,625,072 B），后续脚本没拦住 scp 上去执行便启动即 `SIGSEGV` 进重启循环（连日志文件都来不及写）。解决：下载临时产物改放工作盘大目录，解压时用 zip 中央目录 `CRC32` 校验 + CI 自带 `sha256.txt` 核对 + ELF magic `7f454c46` 检查全部通过后落盘，手机端 `scp` 后再核对 sha 与 bind 后 sha、启动后核对 `/proc/<pid>/exe` sha 三重一致。
  3. **事件发送时机**：测试用虚拟 uinput 键盘/手柄若创建后 1 秒发键、几秒就销毁，低帧率下 SDL 尚未完成手柄/键盘打开会导致按键丢失（表现为“钩子没触发但文本框收到字”）。保持设备创建后 ≥4 秒、发键后保持 ≥5 秒再销毁，并给点击留 3.5~5 秒 settle 再读状态/截图。夜间测试先把系统音量 `amixer sset Master 0%` 静音，结束后调到 **6% 低音量不静音**。
- **真机逐项截图验证结果（当前手机最终二进制 sha256 `026832f7b3f415fb78bc615ff7575caf8b2f71bd3667b25c2afaccb41ae2a97d` 与入包预编译二进制逐字节一致）**：
  - 深色首页（游戏软件排）与浅色首页均按官方 HOS 排布：青标题在上居中、小圆角近方形封面+贴边细青框、无光环圆头像、右上 `时间 Wi-Fi 电量% 横向带闪电电池`、偏左 90px 间距圆图标、底部单细线 + `+ 选项`/`A 开始`。
  - 删除全部 14 个测试假 ROM 和测试 `gamelist.xml`（原本不存在该文件）与测试封面后，首页干净落到 **6 个彩色 Switch 应用磁贴**兜底界面（浅色已实截确认干净漂亮），标题在上方居中，无残留「更多」重复卡。
  - 深/浅主菜单、子菜单（纯文字无行首图标、青框选中卡+左内竖条+清晰间距、底部「返回」按钮不被遮）；浅/深 5×2 网格（含 33 项工具/全库实封面网格与空收藏夹网格，右下 `+ 选项`/`B 返回`/`A 启动` 提示在浅底下清晰深色可读，底部单横线）。
  - 触屏退出全部无手柄验证通过：咪咕页根页右上返回回主菜单、子页右上返回回咪咕主页；手柄检测页右上返回回主菜单；USB OTG 设置页底部返回回主菜单（OTG 状态前后完全未变）；Wi-Fi 页底部「返回」（x≈795）回首页；手柄和蓝牙设置页底部「返回」回首页；屏幕键盘「取消」（右下）关闭；网格右下「B 返回」提示点击直接回首页；电源菜单点空白处关闭（休眠默认选中，未碰重启/关机）。咪咕页 1P 子页测试未点任何手柄绑定/清除行。
  - 弹窗：浅色 `GuiMsgBox`（更新游戏列表确认）为白色圆角卡 + 青按钮，点「否」干净关闭不改列表。
  - 软休眠唤醒：在最终二进制（`026832f7…`）上模拟休眠（背光写 0、标记文件写入、CPU 切 `powersave`）后发手柄 A 键，3~5 秒内标记文件消失、背光恢复 8、governor 恢复 `ondemand`；OSK 开着时用键盘唤醒同样不再往框里打多余字符。
- **充电与“不显示在充电”核查结论**：测试期间多次读取电源节点，电池长期为 `status=Charging`、充电电流约 +240~350mA，容量从 66% 稳步升到 **99%**（半小时左右充约 9%，充得慢是输入净电流偏小而非没充）。用户看到“不显示充电”的时刻对应充电芯片 `ncp1854` 报 `chip lost its configuration (CTRL2=0x16), re-initialising` 重新识别配置的短暂停充窗口，那时 `status` 会短暂掉到 `Not charging`，恢复后图标与充电闪电正常（右上角放大图实测电池轮廓内有闪电符号）。建议充电用 5V/2A 墙充直插而非低电流 USB 口。测试全程 USB `force_role=auto`、`role=device`、手动 OTG `/run/v168-usb-otg=0` 未动。

#### 11.17.4 定制 ES 二进制与 rootfs CI 产物（全绿）

- **定制 ES 源码与构建**：上游基线 `dbeda55f43e124463ee61246563dfdfa67a87423` + `es-custom` 分支 `systemview.patch`。最终入包二进制由 `es-custom` 分支提交 **`54a9c1c5d6ebc4aa00af11c406f346340205fcf7`**（补丁含全部未跟踪新文件 `git add -N` 后完整 `git diff`，在干净上游树上 `git apply --check` 通过）的 **`build-es-custom` run `52788567684`** 构建全绿，产物 artifact `es-custom-bin` ID **`18255369990`**（下载后 CRC32 与 CI `sha256.txt` 双重核验）。
  - 二进制大小：**10,625,072 B**，sha256 **`026832f7b3f415fb78bc615ff7575caf8b2f71bd3667b25c2afaccb41ae2a97d`**。
  - 已写入 `rocknix/prebuilt/emulationstation` 并同步更新 `rocknix/build-rootfs.sh` 中 `PATCHED_ES_SHA256`（rootfs 构建时强校验，CI 通过即证明包内二进制哈希一致）。
- **rootfs 打包 CI**：提交到 `main` 的 commit **`e87415e`**（提交信息 `rocknix: Switch HOS 视觉与交互定稿（深浅双配色、纯触屏可达与验机二进制入包）`），`rocknix.yml` 自动触发 **run `52789710535`**（链接：https://github.com/kesry-mobile/v168-ci/actions/runs/52789710535），全部步骤（含 `build-rootfs.sh` 内部 squashfs/XML/SHA256/主题自检）**全绿 completed/success**。
  - Artifact `v168-rocknix`：**ID `18258510867`**（大小 2258821184 B，URL：https://github.com/kesry-mobile/v168-ci/actions/runs/52789710535/artifacts/18258510867）
  - `v168-rocknix-rootfs.simg`：**2,250,897,392 B**，sha256 `45e633da11462c2a47c5d1af637791f73c1546fdc3e1fd0d4b7da4aaf841b456`
  - `boot-rocknix-v168.img`：**10,936,320 B**，sha256 `1d226e36e9a224ce446d3cb5ecf39e693683115ab757a4010214fda885a99a0e`
- **升级兼容修正（同 commit 入包）**：
  - `v168-ui-prefs` 一次性标记升级为 **v6**（`/storage/.cache/.v168-ui-prefs-v6`），升级刷机保留旧 `/storage` 的设备首次开机一次性写入 `ThemeSet=New-Switch2`、`GamelistViewStyle=basic`、`FullScreenMenu=true`、`ShowHelpPrompts=true`、`EnableSounds=true`、`InvertButtons=false`（不覆盖用户之后改的 `subset.color-scheme` 深浅色偏好），成功后清理 v2~v5 旧标记。
  - quirk `001-device_config` 每次开机建立内置主题软链前，若发现 `/storage/.config/emulationstation/themes/<主题>` 是**实体目录而非软链**先删除再 `ln -sfn`，避免旧目录挡住新包 `/usr/share/themes` 软链导致刷机后仍用旧主题。
- **刷机与当前真机状态说明**：内核分支与 initramfs 逻辑未变，更新只需 `fastboot flash linux v168-rocknix-rootfs.simg`（不清 `/storage`；会盖掉共用 `linux` 分区的 Debian）。**当前测试手机尚未刷写 rootfs 分区**（用户要求能不重启就不重启）：手机上通过单文件 `mount --bind` 热挂载运行着与包内完全相同的定稿二进制（sha `026832f7b3f415fb…`），主题已同步在可写的 `/storage/.config/emulationstation/themes/New-Switch2`（与仓库 `themes/New-Switch2` 内容一致），手机重开会失效（需刷一次上面的新 rootfs 永久固化；不刷前重开会回到手机原 rootfs 二进制）。手机当前停留在干净浅色 Switch 应用磁贴首页、背光 8、音量 6% 低音量、电池正常充电中、USB OTG 保持 auto/device 未开启 host。

### 11.18 2026-12-31 首页底栏按官方 Switch 彩色线稿风格重做 + 其余子界面逐项补测（ES 定稿 sha `6fd4f13e2f91…`）

#### 11.18.1 首页底部工具栏：按官方 `ResidentMenu` 彩色线稿底栏重做

用户要求「首页这几个工具栏按照 switch 主界面来做」。再次对照从网上拉取的官方 `ResidentMenu` 深/浅色参考图逐像素测量：
- **圆底颜色实测**：浅色模式圆底是纯白 `rgb(255,255,255)`（`#FFFFFF`）；深色模式圆底是中灰 `rgb(80,80,80)`（**`#505050`**）。
- **图标是彩色线稿而非粗实心单色**：官方底栏图标的典型特征为「细/中线宽彩色线稿 + 大留白」——红、绿、橙、蓝、青彩色线稿图标，齿轮与电源用中性灰（实测深色齿轮/电源主色 `rgb(220,220,220)` ≈ `#DCDCDC`、浅色 `rgb(110,120,120)` ≈ `#6E7878`），图标内尺寸约占圆直径一半。左下角官方是 68×29px 的掌机双柄轮廓小图标（bbox `x=55..123, y=669..698`）。
- **本次实现**（替换原来的粗实心白色/单色图标）：
  - 新增 7 个矢量线稿图标 `themes/New-Switch2/_inc/bar/s2bar0.svg`～`s2bar6.svg`（SVG 内自带线稿色，C++ 用白色 tint `0xFFFFFFFF` 保留原生彩色；齿轮/电源 SVG 用纯白再按深浅色 tint 成 `0x6E7878FF`/`0xDCDCDCFF`）：依次为**珊瑚红爱心线稿（收藏）`#EE4C3D`、绿色 Wi-Fi 信号线稿 `#44B53C`、蓝色手柄线稿 `#1E90E8`、橙色放大镜线稿 `#F06830`、青色扳手线稿 `#1EAEA8`、中性灰齿轮线稿、中性灰电源符号线稿**。功能索引与 `activateSwitchBar` 点击映射完全不变。
  - `SystemView` 底栏圆底改 `light ? 0xFFFFFFFF : 0x505050FF`；图标尺寸改 `dia * 0.50`（留白与官方一致）；选中圆图标仍有细青色外圈提示焦点。
  - 左下小图标换 `_inc/icons/console-outline.svg`（双柄掌机线稿，无品牌 logo，白色描边按 `SwitchUI::text()` tint 深白浅黑），尺寸与位置按实测 bbox 精确放置 `W*0.053, H*0.04` at `(W*0.043, H*0.928)`。
  - 真机浅色和深色首页均截图核验：白圆/中灰圆 + 彩色线稿观感与官方 `ResidentMenu` 底栏一致、左下掌机轮廓图标大小清晰（手机可删假 ROM 后落在 6 彩色应用磁贴页，底栏与软件排页的底栏相同）。
  - **顺手汉化**：`游戏合辑设置` / `元数据抓取器` 等多选列表右侧原显示英文 `3 SELECTED`/`1 SELECTED`（上游 `ngettext("%i SELECTED")` 中文未翻译），在 `OptionListComponent.h` 对 `Language` 以 `zh` 开头时改为 `已选 %i 项`，真机截图确认显示 **`已选 3 项` / `已选 1 项`**。

#### 11.18.2 其余子界面逐项点测（新增页面均截图看过、底部返回按钮坐标逐一核实）

使用校准后的绝对指针（`UI_ABS_SETUP` 设置 `resolution`，`libinput debug-events` 验证 `POINTER_MOTION_ABSOLUTE` 百分比 = `x/1280, y/720` 精确 1:1），严格「点一步 → 截图核对 → 再点底部返回」，纯触屏无手柄测试：
- 安全红线全程遵守：没点「退出」行（不是子界面）、没点开始抓取/更新、没碰 OTG 开关、没开始手柄映射、没配对/删除手柄或清除咪咕绑定、没启动任何游戏、没改音量/网络/时区/语言/屏保设置（测试期间系统 Master 静音为 0%，结束后恢复 **6% 低音量不静音**）。
- **主菜单子页（点进去 + 底部「返回」纯触屏退出均通过）**：
  - `游戏合辑设置`：分组行/开关/排序值显示正常，底部单「返回」`(640,658)` 干净回主菜单。
  - `声音设置`：系统音量滑条（静音测试时 0%）、音乐音量、开关组均按 HOS 配色显示，底部单「返回」`(640,658)` 退出正常。
  - `网络设置`：IP 地址 `192.168.1.16`、网络状态「已连接」、启用 Wi-Fi 开关等显示正常（顶部分组标题沿用上游「系统信息（CPU/GPU）」字样属上游命名，不影响布局与返回），底部单「返回」退出正常，网络连接全程未断（IP 保持 `192.168.1.16`）。
  - `元数据抓取器`：顶部 Tab `抓取封面元数据 / 选项 / 账户` + 筛选行 + 底部**双按钮**布局干净（`开始抓取` 左、`返回` 右）；发现盲点坐标 `(640,658)` 会落在两按钮中间缝里（所以没退出也没误点抓取），按实测右侧「返回」中心 **`(719,660)`** 点击后干净回主菜单，全程未开始抓取。页内计数 `1 SELECTED` 也已随上面修复一并汉化为「已选 N 项」。
  - `更新和下载`：只打开截图看布局（下载项 `主题`、`The Bezel Project`，`检查更新`/`强制下次检查更新` 均关闭、`开始更新` 行**从未点击**），点底部单「返回」`(640,658)` 干净回主菜单。
  - `系统设置`：只点第一行只读子页 **`系统信息（CPU/GPU）`** 进入并截图（显示 `V168`、`MediaTek MT6737T (4x Cortex-A53)`、CPU 频率/最大频率、`ARM Mali-T720 MC2 (Panfrost)`、内存 1915 MB 等，底部单「返回」干净），然后**底部「返回」三连点**从 `系统信息 → 系统设置 → 主菜单 → 首页` 一路纯触屏干净退回首页（有最终截图确认）。语言/时区/省电模式选择器未碰。
- **手柄相关子页**：
  - `手柄和蓝牙设置` 子项 `手柄按键映射`：点进去弹出深色 HOS 圆角说明确认框（`确定` 青 / `取消` 灰），点「取消」`(748,535)` 未进入映射流程，再点底部「返回」回主菜单。
  - 之前已测的 `咪咕手柄`、`手柄检测`、`USB OTG 模式`（只进出不碰开关）在本轮新二进制同一交互逻辑下保持可达与可退出。
- **游戏网格与选项子界面**：底栏第 5 个圆图标「工具」（`s2bar4` 青色扳手图标，中心 `(648,545)`）点击进入 **Tools 5×2 深色封面网格**（17 款工具、`1/2` 页码胶囊、顶部/底部单细线、右下 `+ 选项 B 返回 A 启动` 深色提示清晰）；点右下 `+ 选项` 提示 **`(1048,675)`** 打开 `GuiGameOptions`（标题 `File Manager`，行 `启动 / 寻找类似游戏… / 删除游戏 / 添加到 收藏 / 抓取封面元数据 / 编辑此游戏元数据`、底部「返回」）——未点启动/删除/抓取行，点底部「返回」`(640,658)` 干净回网格，再点网格右下「B 返回」提示干净回首页。

#### 11.18.3 热挂载排障经验补充（测试工具链记录，供以后复用）

- **uinput 鼠标一定要调 `UI_DEV_SETUP` + `UI_ABS_SETUP`（28B 含 `resolution=1`）**：用 legacy `uinput_user_dev` 结构体写 `absmax` 创建的鼠标，libinput 报 `cap:p` 但**不带 `calib`**，注入 `ABS_X/Y` 时 `libinput debug-events` **完全不发 `POINTER_MOTION_*` 事件**，只发 `BTN_LEFT`，导致 SDL 一直在旧光标位置点击（之前反复点到 `k` 键多出字符就是旧光标停在 `k` 上，并非坐标缩放也不是 C++ 点击 bug）。改用 `UI_ABS_SETUP` 后 libinput 报 `cap:p ... calib` 并正确发 `POINTER_MOTION_ABSOLUTE`，`hitTest`/`mIsMouseOver` 与按下松开全部正常，`ButtonComponent` 单击一次即触发。
- **别把虚拟键盘键位当 B 返回盲按**：本机 `es_input.cfg` 键盘 `a`=`x`（SDL 120，Linux KEY_X 45）、`b`=`z`（SDL 122，Linux KEY_Z 44）；另外 sway 键盘映射下 uinput 键码行为与直觉不同，在 Wi-Fi 页误用键盘测“返回”曾误触发 `连接` 弹出密码框。子界面验收统一用校准鼠标点屏幕按钮最稳，且每步截图确认避免误点「连接/开始」类按钮。
- 测试前保持系统静音（`amixer sset Master 0%`），测完全部结束后恢复低音量 6% 并 unmute。

#### 11.18.4 定制 ES 与 rootfs CI 产物（本轮最新全绿，替代 11.17.4 作为最新下载）

- 定制 ES：上游 `dbeda55f43e124463ee61246563dfdfa67a87423` + `es-custom` 分支最终提交 **`c4070d00e63472c570f83fee6aaecbcc2c4a4fea`**（`systemview.patch` 含 `git add -N` 全部新文件，干净上游树 `git apply --check` 通过）的 **`build-es-custom` run `52822553701`** completed/success，artifact `es-custom-bin` ID **`18271090936`**（CRC32 与 CI `sha256.txt` 双重核验通过；中间纯底栏版 run `52820502783` 也曾全绿并在真机截图核验过底栏视觉）。
  - 二进制大小：**10,559,536 B**，sha256 **`6fd4f13e2f910ed580414e4be2ab8ce1783586f802a7ad2d192345741045c793`**（`rocknix/prebuilt/emulationstation` 与 `build-rootfs.sh` `PATCHED_ES_SHA256` 已同步此值，rootfs CI 强哈希自检通过）。
- `main` 出包提交 **`eaa95e3`**（完整 `eaa95e3aa63b01195474dac95b96a2d9aa22862d`），`rocknix.yml` **run `52824647051`**（https://github.com/kesry-mobile/v168-ci/actions/runs/52824647051）**全绿 completed/success**（含包内 ES 强哈希断言与主题/系统自检）：
  - Artifact `v168-rocknix`：**ID `18272271756`**（https://github.com/kesry-mobile/v168-ci/actions/runs/52824647051/artifacts/18272271756）
  - `v168-rocknix-rootfs.simg`：**2,250,897,392 B**，sha256 `d4593bf84e0c160f4c2c7a339b4c6320f26a56a1fe0b76d77aafdfb4793b1cc7`
  - `boot-rocknix-v168.img`：**10,936,320 B**，sha256 `8ecc8081c6574ac1cf93629c36b4f8ae41bee23d82aaaa91245751a1dd84efc8`
- **当前手机状态**：仍按用户「能不重启就不重启」要求通过单层 `mount --bind` 运行上述同一哈希二进制（已核对 `/proc/<pid>/exe` sha256 一致），可写目录主题已包含全部新 SVG 图标，停留在**浅色 Switch 首页（新彩色线稿底栏）**，背光 8、音量 6% 低音量不静音、电池 100% 正常、OTG `auto/device/0`；手机 `/tmp` 测试脚本与截图已全部清理。永久固化只需刷 `fastboot flash linux v168-rocknix-rootfs.simg`（不清 `/storage`）。

### 11.19 2026-12-31 单「合集账号」头像入口与游戏/封面懒加载复用（用户想法落地定稿）

#### 11.19.1 需求收敛与最终交互

用户提出：「我们游戏是合集，可以把一个游戏合集当作一个游戏账号，账号头像由我们设计」。讨论中经过两次明确收敛：
1. 原设想顶栏放最多 4 个合集头像 -> 用户改为 **「左上角就一个账号就行，点击头像进去可以切换合集」**（顶栏只保留**一个**当前账号头像）。
2. 原计划在软件排末尾保留一张「合集」磁贴 -> 用户改为 **「不保留这个了，游戏里面可能有很多个游戏，需要懒加载」**（首页软件排**只放当前合集的游戏封面，不再放任何合集/工具磁贴**；合集切换入口就是左上角那一个账号头像）。

最终交互闭环：
- **顶栏左上**：只显示 **1 个**圆形账号头像（当前选中合集对应的设计头像），位置按官方 `ResidentMenu` 头像坐标（左边距 `0.046875W`、直径 `0.0833H`、中心 y≈0.09H），右侧紧跟淡色小字 **`当前：<合集名>`**（像 Switch 账号昵称提示）。头像或旁边昵称文字区域都可点击（热区约 `x 32..410px, y 18..108px`）。
- **点击头像（或手柄 `SELECT` 键）** → 进入 **`切换合集`** Switch 全屏列表页（继承 `GuiSettings`，自动带底部「返回」按钮与 `BUTTON_BACK` 关闭）：
  - 列出全部非空游戏合集账号（自定义/启用合集优先，其次是本机有游戏的可见平台合集；排除收藏夹、favorites/all、tools、music、pico8 等非游戏合集，并按指针去重）。
  - 懒加载取舍：切换列表**不预扫描各合集游戏数量**——当前已激活合集右侧显示真实 `N 款 · 当前`，其余合集显示 `进入切换`，避免为了显示计数把几十个合集的全部 ROM 遍历排序一遍。当前行在打开时默认获得光标（`setCursorHere`）。
  - **触屏**点某合集行 → 切换当前合集账号并自动关闭切换页回到首页；**手柄**上下选行 + A 切换、B 或底部「返回」退出（不改变当前选择）。
- **首页软件排**：只显示**当前选中合集自身的完整游戏列表**（按 LastPlayed 最近游玩优先、名称排序、组内路径去重），不再在末尾放「合集」或「更多」卡；顶栏头像同步切换为该合集对应的头像款式，昵称文字同步更新。
- **手柄补充路径**：代码里实现了软件排按方向键 `up` 聚焦左上头像（`mAvatarFocus=true` 显示青色光圈，`A` 打开切换页、`B/down` 回软件排，底部提示切为 `B 返回 A 选择`），以及 `SELECT` 直接打开切换页（`SELECT` 已在模拟手柄实测通过）。
- **0 个游戏合集时的兜底**：顶栏显示默认橙色街机头像（不显示昵称字），软件排维持原有 6 彩色应用磁贴；此时点击左上头像仍会打开「切换合集」页并显示「当前暂无游戏合集，进入全库列表看看」行 + 底部「返回」（点返回可干净回首页，该路径也已真机截图验证）。

#### 11.19.2 原创头像设计（`themes/New-Switch2/_inc/avatars/profile0..5.svg`）

设计了 6 款扁平插画风圆形 SVG 头像（`viewBox 128×128`，圆底 `<circle r="64">` + 白色扁平剪影插画 + 圆内底色点缀细节，画布四角透明天然成圆形）：
- `profile0.svg`：**暖珊瑚橙 `#F28C52` + 街机摇杆台**（白色圆头摇杆杆身与带两键圆底座的街机台造型）
- `profile1.svg`：**薄荷绿 `#46B892` + 手柄**（白色圆润手柄剪影，薄荷绿十字键与双圆点键）
- `profile2.svg`：**天空蓝 `#42A5E8` + 复古竖版掌机**（白色圆角机身、蓝屏框、十字键与斜排双圆钮）
- `profile3.svg`：**紫罗兰 `#9A7BE0` + 游戏卡带**（白色卡带外形、上方两侧圆切口、紫色标签框内嵌白色五角星，呼应 Switch 卡带）
- `profile4.svg`：**樱桃红 `#EC5B68` + 星章**（白色圆角五角星剪影）
- `profile5.svg`：**暖金黄 `#E8B23A` + 奖杯**（白色奖杯双耳杯身与底座）

分配规则：按 `mHomeCollections` 列表序号 `i % 6` 依次分配（第 1 个合集固定橙街机、第 2 个固定绿手柄、第 3 个固定蓝掌机、第 4 个固定紫卡带……前 6 个合集头像绝不重复，切换合集时头像变化直观可辨）。

#### 11.19.3 懒加载与组件窗口复用实现（大合集不卡、不爆内存）

- **候选合集枚举零游戏扫描**：`buildSwitchHome` 不再像旧版那样为全部机种和全部合集循环 `getFilesRecursive` + 排序 + 全局 `seenPaths` 去重；只枚举非空 `SystemData` 合集/平台对象放入 `mHomeCollections`（每个合集账号后续加载自己完整游戏列表，不会因旧版跨合集全局 `seenPaths` 去重而丢掉多合集共有游戏）。
- **只加载当前选中合集**：`loadActiveCollectionTiles(SystemData* sys)` 只对当前 `mActiveCollectionSys` 调 `getFilesRecursive(GAME)` 做内存 `FileData*` 指针过滤、组内 `unordered_set` 路径去重与 LastPlayed 排序，生成轻量 `SwitchHomeTile` 元数据（文字、指针、哈希底色；`iconPath` 置空作为懒解析标记）。非当前合集**完全不取游戏列表、不排序、不解析封面路径**。
- **固定 14 个循环复用组件槽位**：`mTileCardBgs`、`mTileIcons`、`mTileFallbackLabels`、`mTileFavBadges` 不再按游戏数一一创建，而是**固定分配 `V168_HOME_POOL_SLOTS = 14` 套**组件只建一次复用：
  - `renderSwitchHome` 只遍历当前光标附近窗口 `[max(0, mHomeCursor-5), min(n, mHomeCursor+9))`（窗口长度恰 ≤14），槽位取 `i % 14`——连续 14 个整数模 14 互不相同，同一帧内槽位永不撞车；槽位外的屏幕外索引跳过不绘制。
  - 用 `mSlotBoundIdx[slot] != i` 判断槽位是否换了绑定的游戏：位置、尺寸、选中框每帧照常平滑更新，而**封面路径 `v168_first_existing`（stat 文件存在性检查）、`ImageComponent::setImage`（贴图解码/缓存加载）和 `TextComponent::setText`（文字纹理缓存）只在槽位换绑那一刻执行**。静止时零 setImage/setText 开销；一个合集几千款游戏也只会缓存/持有可见窗口附近的少量贴图。
- **实机验证（真机热挂载 `mount --bind` 单层，不重启手机）**：
  - 临时在 `nes/snes/genesis/gb` 放入不同数量的测试空文件（FC 120 个、GB 15 个、SFC 30 个、MD 20 个，仅几十字节测试名文件，不启动游戏），ES 启动后左上橙色街机头像 + `当前：Nintendo Entertainment System`，软件排只出 `FCGame_001…`。
  - 点头像 `(90,65)` 进 `切换合集`：4 行（当前 NES 行默认选中并显示 `120 款 · 当前`），点 `Game Boy` 行自动关页回首页 → **左上头像变为薄荷绿手柄款、文字变 `当前：Game Boy`、软件排变 `GBGame_001…`**（截图逐项确认）。
  - 切回 120 款 NES 合集连续横滑 7 次使光标越过 14 槽位循环边界到 **`FCGame_022`**：截图确认**上方青色标题 `FCGame_022` 与青框内卡片上的文字 `FCGame_022` 完全一致**，相邻卡 21/23/24/25 顺序严丝合缝——懒加载槽位循环复用无错位、无串图。
  - 底部「返回」关闭切换页、深色模式首页与深色「切换合集」页、手柄 `SELECT` 打开切换页均已实测截图通过。（说明：模拟 uinput 手柄发 `BTN_DPAD_UP` 时因测试设备 dpad 绑定未匹配未点亮 `mAvatarFocus` 光圈；该分支代码与现有方向键导航同样走 `isMappedLike("up")`，逻辑简单直接。）
  - **测试后清理**：185 个测试文件全部按前缀删除（核对四个 ROM 目录已恢复为空目录、无测试 `gamelist.xml`），恢复浅色 `light` 并软重启 `essway.service` 回到真实无游戏状态（6 应用磁贴 + 单默认头像），并在该状态下实机验证点头像进空态切换页再底部「返回」回首页正常；手机 `/tmp` 测试脚本与截图全部删除，恢复 **6% 低音量不静音**、背光 8、OTG `auto/device/0`。
  - 编译小插曲记录：首次懒加载重构因替换 `mHomeTiles.clear()` 区段连带删了局部变量 `cardSprite/fontPath/whiteTex/themeDir` 声明在 CI 报编译错（run `52890369964`），补齐声明并改圆底引用为 `SwitchUI::asset` 后于 `01aae09` 全绿（CI run `52891054907`）——全部由 CI 编译验证，本地未编译（遵守硬规则）。

#### 11.19.4 本轮定制 ES 与最新全绿镜像产物

- 定制 ES 源码：上游 `dbeda55f43e124463ee61246563dfdfa67a87423` + `es-custom` 分支提交 **`01aae094c5ab64823f76d292d8b126bbca7af171`**（`systemview.patch` 在纯上游基线 `git apply --check` 与 `git apply` 验证通过）的 **`build-es-custom` run `52891054907`** 全绿，artifact `es-custom-bin` ID **`18300021189`**（CRC32 与 CI `sha256.txt` 双重核验）。
  - 二进制大小 **10,559,536 B**，sha256 **`39db8deecbf65df65e17b06d2303fc257f6e5281352bc5b9e63870ded3cdb97a`**（已写入 `rocknix/prebuilt/emulationstation` 与 `build-rootfs.sh` `PATCHED_ES_SHA256`，rootfs CI 强哈希断言通过）。
- `main` 提交 **`17b2f35`**（`17b2f3518613db9f6c84fc02204a23eea53dc2da`），`rocknix.yml` **run `52892620360`**（https://github.com/kesry-mobile/v168-ci/actions/runs/52892620360）**全绿 completed/success**：
  - Artifact `v168-rocknix`：**ID `18301001686`**（https://github.com/kesry-mobile/v168-ci/actions/runs/52892620360/artifacts/18301001686）
  - `v168-rocknix-rootfs.simg`：**2,250,897,392 B**，sha256 `138acf427eec044fbc6f4900ef8804aa2c987f2077f355ce9106e42929d51b8e`
  - `boot-rocknix-v168.img`：**10,936,320 B**，sha256 `696e6e26f8e1837a5d210ca7ef92ea8842bbf42a68b27ea38f2387b1655392af`
- **当前手机状态**：热挂载运行与包内完全相同的二进制（已核 `/proc/<pid>/exe` sha256），主题目录含 6 款新头像 SVG，停在浅色干净首页（无测试 ROM 时的 6 彩色应用磁贴 + 左上橙色账号头像），音量 6% 低音量、背光 8、电池正常、OTG 未开启 host。永久固化仍需 `fastboot flash linux v168-rocknix-rootfs.simg`（不清 `/storage`）。

### 11.20 2026-12-31 底栏 6 圆定稿、圆底抗锯齿与充电呼吸特效、设置功能路径对齐 Switch

#### 11.20.1 底栏圆图标：数量对齐 Switch（6 个）、去掉 Wi-Fi 保收藏、矢量圆底去锯齿

用户三连问反馈：① 有没有充电特效；② 控制条边缘像素点多不像 SVG；③ 控制栏数量与 Switch 相比怎么样；随后明确 **「去掉 Wi-Fi 入口吧，保留收藏入口，WiFi 从设置进去」**。

- **数量对比**：我们原底栏是 **7 个圆图标**（多一个 Wi-Fi）；**官方 Switch 1 HOME 底栏是 6 个圆图标**（News/新闻、eShop/商店、Album/相册、Controllers/手柄、Settings/设置、Sleep/Power 休眠电源）。现已对齐为 **6 个圆图标**：从左到右 **收藏（红爱心线稿 `s2bar0.svg`）、手柄（蓝手柄线稿 `s2bar2.svg`）、搜索（橙放大镜线稿 `s2bar3.svg`）、工具（青扳手线稿 `s2bar4.svg`）、设置（灰齿轮 `s2bar5.svg`）、电源（灰电源符号 `s2bar6.svg`）**。**Wi-Fi 圆图标已从底栏去掉**（连同无游戏时首页彩色应用磁贴里的 Wi-Fi 磁贴也换成了「收藏夹」心形磁贴，首页不再直接摆 Wi-Fi 入口），Wi-Fi 统一从 **「设置 → 网络设置 → Wi-Fi 网络」** 进入（真机点测成功打开 SSID 列表 `301`/`301-2` 等并两级「返回」干净退回）。
- **功能索引同步改 6 无遗漏**：`V168_HOME_BAR_COUNT=6`（放到文件顶部常量区供前面 `input`/`onMouseClick` 引用，修一次因声明在文件中段导致的编译错）；手柄左右循环 `% 6`、点击命中循环与热区、`barFiles`/`barTipNames` 长度、`activateSwitchBar` case 0..5 全部同步；无游戏时 6 个彩色应用磁贴的 `appAction = 101 + k` 映射同步指向新的 0..5 索引。真机抽测第 1 个红爱心（中心 x≈364）打开 `收藏夹` 网格、点右下 `B 返回` 提示回首页；最后电源圆（中心 x≈814）打开电源菜单、点空白处干净关闭。6 圆中心位置按 `W*0.46` 对称居中排布（间距约 90px）。
- **圆边锯齿根因与修复**：之前图标已经是 SVG，但**圆底和青色光圈还在用 `circle.png` 位图**拉伸，所以圆边有像素阶梯感。新增 **`_inc/bar/s2-circle.svg`**（160×160 画布、圆心 80 半径 78.5 的纯白圆），底栏圆底、选中光圈、电源菜单圆图标底、左上头像焦点光圈全部换用该矢量圆并调用 **`setIsLinear(true)`**（线性纹理过滤）。真机 2.5 倍放大截图确认圆边顺滑无像素台阶。
- **充电呼吸特效（新增动态效果）**：此前只有静态 `battery-icon-charging.svg` 闪电图标，没有动态充电特效。现在 `SystemView` 每 **1.5 秒**只读一次 `/sys/class/power_supply/battery/status`，**仅当精确等于 `Charging`** 时在渲染 `s2-status` 前对其中 `BatteryIconComponent`（通过 `dynamic_cast` 在 extras 子树查找一次缓存指针）施加 `opacity = 0.45 + 0.55*(0.5+0.5*sin(t))` 的正弦呼吸透明度（约 1.5 秒一个周期柔和呼吸明暗）；非充电状态强制恢复 `setOpacity(1.0)` 完全不透明，不改变布局尺寸、不读写充电寄存器。诚实说明：测试期间手机充电器一直未恢复输入（电池处于 `Discharging`），所以真机上实测到的是**非充电稳定不透明**路径与不影响布局的结论；充电呼吸分支按真实 `status == "Charging"` 门控，代码编译入包。

#### 11.20.2 设置页「功能路径」对齐 Switch（设置里面的结构按 Switch 分类整理）

用户强调 **「设置页里面的也对齐 switch 吧，按需调整」「特别是设置里面的功能路径要对齐」**。在 `GuiMenu` 内新增 `buildSwitchRootMenu()`（只在 `SwitchUI::active() && isFullUI` 时走 Switch 专用根目录，非 Switch 主题完全保持原 `GuiMenu` 行与 `addVersionInfo()` 不变）：

- **顶部样式对齐官方 `Set`**：根标题直接叫 **「设置」**，跳过 `addVersionInfo()`（去掉英文 `ROCKNIX 20261201 (official)` 副标题）；`MenuComponent::setSubTitle` 在 Switch 模式下直接按空副标题处理，标题下 `BORDER_BOTTOM` 分隔线颜色设为 `SwitchUI::line()`（浅/深对应的干净细灰线）；`MenuComponent` 新增原生 `update(int deltaTime) override`，Switch 模式下每帧同步 `mBackground` 纯色底（构造时改贴 `pixel.png`）为 `SwitchUI::bg()` 与分隔线色，使主题重载后菜单背景不会滞留旧配色。Switch 根分支显式补了 `mMenu.addButton(_("BACK"), _("go back"), [this]{ delete this; })`（首次提前 return 漏加导致底部无返回键，截图发现后立即补上并实测有效）。
- **一级分类（8 行纯列表无杂项）与各分类内部功能路径**（全部复用原 `GuiMenu` 现成的 `openXxx()` 或原页面类，零复制设置逻辑、零假入口；真机每个子页均截图核对并从底部「返回」纯触屏退回）：
  1. **网络设置**（对齐 Switch 网络/互联网设置）→ 原网络设置页（内含 IP 状态、`Wi-Fi 网络` 行）。功能路径 **设置 > 网络设置 > Wi-Fi 网络** 已真机点进 Wi-Fi 列表再两级返回验证（Wi-Fi 底栏去掉后这里畅通）。
  2. **手柄与传感器**（对齐 Switch Controllers and Sensors）→ 二级 Switch 列表含 `手柄与蓝牙设置`（原蓝牙/映射页）、`手柄检测`（V168 特有功能归入此路径，对应 Switch 测试手柄输入）、`咪咕手柄`（V168 手柄配对特有项归入此类，不再散在一级主菜单）。
  3. **主题**（对齐 Switch 浅色/深色主题）→ 二级「主题」页直接两行 `浅色`、`深色`（当前行右侧标 `当前` 并默认光标选中当前行）。点任一行：写 `Settings subset.color-scheme` 并 `saveFile()` → **原生 `themePage->close()`（`delete this` 只关主题页自己，绝不手动循环删窗口栈）** → 再调原生 `CollectionSystemManager::updateSystemsList() + ViewController::get()->reloadAll(window)` → 下层根菜单背景由上面的 `MenuComponent::update` 自动同步为新 `SwitchUI::bg()`，得到完全一致的新配色首页。真机用「轮询 grim 直到 PNG >15000B 非黑画面」做门禁连续测了 **深→浅→深→浅 三次切换**，三次都干净落在新配色首页（浅底深字/深底浅字一致、6 圆底栏与头像完整），无黑屏无残色，`es_settings.cfg` 最终正确保存 `subset.color-scheme = "light"`。
  4. **屏幕亮度**（对齐 Switch 屏幕亮度）→ 二级页复用原生的 `ApiSystem::getBrightness` + `SliderComponent`（5% 步进 `setBrightness` 并写 `display.brightness`），截图实测滑条显示 `62%` 与当前背光值一致，未拖动修改亮度，底部「返回」干净退出。
  5. **声音设置** → 原声音设置页（一层直达）。
  6. **数据管理**（对齐 Switch 数据管理思路收纳游戏数据设置）→ 二级列表含 `游戏设置`、`游戏合辑设置`、`元数据抓取器` 三项，各底部「返回」退出验证通过（进抓取器测试仍未点开始抓取）。
  7. **睡眠与屏保** → 直接打开原 `openScreensaverOptions()` 屏保/等待时间设置页（含 5m 屏保等待滑条与屏保样式），底部「返回」退出。
  8. **系统**（对齐 Switch 底部 `System/系统` 分类）→ 二级列表含 `系统信息（CPU/GPU）`（原硬件信息页）、`更新和下载`（Switch 主机更新路径）、`系统设置`（原语言/时区/12小时/省电等页）、`用户界面高级设置`（原 `openUISettings()` 主题集/屏保/触屏高级项收纳至此）、`USB OTG 模式`（V168 特有硬件项归入系统分类，测试只看列表进出不碰开关）、`退出菜单`（原退出入口归此处，测试中未点该执行项）。每个子菜单底部「返回」与根页底部「返回」全部纯触屏退出验证通过。
- **踩坑记录（诚实记录）**：第一版「主题」用 `OptionList` 弹竖排下拉并留在旧根页重载主题，导致旧根页 `mBackground` 保留旧浅色而文字已变深（背景与文字不同步）；随后尝试先 `reloadAll` 再 `while (window->peekGui()... delete)` 手动删栈出现黑屏（此时 `essway` 软重启后前 14 秒截图为未出首帧纯黑，稍后画面确认恢复）。最终定为**原生 `themePage->close()` + 原生 `reloadAll` + `MenuComponent::update` 实时同步背景色**，并以「非黑 PNG 大小轮询」代替固定秒数截图后稳定通过。

#### 11.20.3 充电排查结论（用户连续问「为什么设备不在充电」）

- 实测时间点电池由早上的 `Full 100%` 一路放电到 **44%**（`status=Discharging`、`current_now≈ -250mA`、`battery/online=0`）；`ncp1854` 报 `status=Not charging`、`online=0`、`input_current_limit=100000`（100mA 默认档）、`usb_type=[Unknown]`。
- **排除 OTG / host 模式与 UI 开关原因**：USB `role=device`、`force_role=auto`、`/run/v168-usb-otg=0`、配置 `0` 全部正常。
- **根因链路（结合内核 `ncp1854` 驱动源码核对）**：USB 连接器节点 `usb-charger-0`（`gpio-usb-b-connector`）虽报 `online=1`，但 MT6328 电量计导出的 **PMIC `CHRDET`（电池 `online` 属性）读到 `0`**；`ncp1854` 驱动 `ncp1854_vbus_present()` 以 `CHRDET` 为准，判为无 VBUS（`chg->vbus=false`），打印 `charger unplugged` 并主动执行 `ncp1854_charge_enable(false)` 与 100mA 输入限流，电池只能放电。同时 UDC（`musb-hdrc`）显示 `state=not attached`、MUSB `softconnect` 读到 `-1`。内核 `journal` 被显示驱动大量 `V168-DDP-FLIPGUARD`（no frame-done / flip 超时）错误打印刷屏导致历史充电日志几秒就滚动覆盖，且该刷屏与持续刷新使机身发热（实测 CPU 温度曾达 81°C）增加静态耗电。
- **处置建议（未动充电 IC 寄存器、未重启手机）**：物理上把充电线两端重新拔插紧、Type-C 插头**翻一面插**（排查 CC1/CC2 单面接触不良），优先换 **USB-A 口 5V/2A 充电头配 A-to-C 线**（规避部分 C-to-C 线 CC 握手失败不供 VBUS）；若拔插后电池 `online`（CHRDET）仍保持 0 则需换一根确认正常的充电线/充电头测试。

#### 11.20.4 本轮定制 ES 与最新全绿镜像产物

- 定制 ES：上游 `dbeda55f43e124463ee61246563dfdfa67a87423` + `es-custom` 分支最终提交 **`46df2cd81ba1c6792ef3913bc3dc495a04441f45`** 的 **`build-es-custom` run `52901518711`** 全绿，artifact `es-custom-bin` ID **`18303569867`**（CRC32 与 CI `sha256.txt` 双重核验通过）。中途 `52895900725`/`52896912987` 曾因常量声明顺序与多余头文件路径报错，均已由后续绿 run 替代。
  - 二进制大小 **10,625,072 B**，sha256 **`629269569ed2da9b634939eda15744f44e913379b0fdb69e9ec5398e3ffd68e9`**（`rocknix/prebuilt/emulationstation` 与 `PATCHED_ES_SHA256` 已同步，rootfs 强哈希自检通过）。
- `main` 提交 **`d62564c`**（`d62564cba966808f4acfff2426d2d73af06888d1`），`rocknix.yml` **run `52902729385`**（https://github.com/kesry-mobile/v168-ci/actions/runs/52902729385）**全绿 completed/success**：
  - Artifact `v168-rocknix`：**ID `18303519917`**（https://github.com/kesry-mobile/v168-ci/actions/runs/52902729385/artifacts/18303519917）
  - `v168-rocknix-rootfs.simg`：**2,250,909,680 B**，sha256 `5269b49f9a60b70d9410e4c8dbd4d70aa3c8be0acbfd097e641941bf88e3a9c3`
  - `boot-rocknix-v168.img`：**10,936,320 B**，sha256 `d3d9ce9227a5b65968022dcb80d6755be7a95a56d7ff4bbd2befc8eb8645a359`
- **当前手机状态**：单层 `mount --bind` 热挂载运行与入包完全相同的 ES 二进制（`/proc/<pid>/exe` sha256 已核对一致），主题含 `s2-circle.svg` 与新头像/底栏 SVG，停在**浅色 Switch 首页（6 圆底栏无 Wi-Fi、保留红心收藏，单账号头像）**，背光 8、音量 **6% 低音量不静音**，电池当前因未恢复输入仍在放电（见 11.20.3 物理排查建议），OTG `auto/device/0`；手机 `/tmp` 测试脚本与截图已全部清理。永久固化只需刷 `fastboot flash linux v168-rocknix-rootfs.simg`（不清 `/storage`）。

### 11.21 2026-12-31 修复非充电态电池图标消失（顶栏电池图标改为几何直绘）

#### 11.21.1 现象与根因定位

用户看首页截图后指出：**「你没发现电池图标没了吗？」**（右上角只有 `xx%` 百分比和 Wi-Fi/时间，百分比右侧没有横电池图标）。复盘截图确认规律：**电池处于充电态（用 `incharge` 闪电横电池贴图）时图标能显示；一旦变为 `Discharging` 后图标就消失**，而 `BatteryTextComponent` 的 `xx%` 文字一直正常。

排查过程（多次主题 XML 实测与源码核对）：
1. 主题内 `battery-icon-0/25/50/75/100/charging.svg` 文件都存在且结构正常，XML 档位标签 `full/at75/at50/at25/empty/incharge` 与上游 `BatteryIconComponent::applyTheme` 完全一致，`queryBatteryInformation()` 也返回 `hasBattery=true`、`level` 正确、`isCharging=false`。
2. 把 `<batteryIcon>` 移出 `<stackpanel>` 改成独立 extra 后图标仍不显示——读 `SystemView::renderSwitchHome` 源码确认 `renderStaticNamed` **只渲染标签为 `s2-bg` 和 `s2-status` 的静态 extra**，其他单独追加的 extra 根本不进渲染列表。
3. 放回 `s2-status` 内无论只写 `<maxSize>1 1</maxSize>`（被 StackPanel 反复用当前宽度调 `setMaxSize` 压宽）还是换 `<size>`，图标都不显示；再读 `ImageComponent::render` 源码（第 628 行）：**当 `mTexture` 未完成加载（或加载异常卡在 `!mTextureLoaded && !mTexture->isLoaded()`）时直接 `bind(); return;`，只画空纹理**，会导致图标一直隐形而不抛异常。既然原版 `BatteryIconComponent` 换图/显隐链路与 `ImageComponent` 贴图加载态在这组放电档 SVG 上不可靠，而继续猜 SVG 光栅化细节成本高，决定**改为最确定的纯几何直绘**。
4. 中间尝试过由 `SystemView` 自持 `ImageComponent` 加载原 SVG（run `52909900962`），上机截图仍未画出（同样卡在贴图加载路径），随后改为零贴图加载方案一次成功。

#### 11.21.2 修复方案（纯几何 drawRect 直绘，零贴图依赖）

- `common.xml`：从 `s2-status` 的 `StackPanel` 中移除 `<batteryIcon>`（不再参与 StackPanel 宽度分配与 `maxSize` 重算），保留 `clock + networkIcon + batteryText`（左到右视觉顺序仍是 `时钟  Wi-Fi  xx%`）；将 `s2-status` 调整为 `<pos>0.56 0.06</pos>`、`<size>0.362 0.05</size>`，让百分比文字右边界停在 `x≈0.922W`（约 1180px）。
- `SystemView`：1.5 秒定时读取电池 `status` 时一并读取 `capacity` 到 `mSwitchBatLevel`。在 `renderSwitchHome` 绘制完 `s2-status` 后、画头像前，直接调用 `Renderer::setMatrix(trans)` + `Renderer::drawRect`（不依赖任何 SVG/TextureResource 加载，必显示）绘制 Switch 风格横电池：
  - 位置：`bx = 0.934W`、`by = 0.085H - bh/2`（垂直中心 `0.085H ≈ 61px` 与时钟/Wi-Fi/百分比严格对齐），宽 `bw = 0.037W`、高按 `48:26` 比例，右边留出触点与约 34px 屏幕右边距；与左侧百分比留有干净间距。
  - 样式：四条边画外壳框、右侧画正极触点；内部按 `capacity/100` 比例画电芯填充条，颜色取 `SwitchUI::text()`（浅深色自动跟随主题文字色，深色模式下自动变浅）；**电量 ≤10% 非充电时电芯填充自动变红（`#E94F4F`）低电量告警**。
  - **充电态与呼吸特效**：`status == "Charging"` 时外壳与触点变为绿色（`#3CC73E`）、电芯亮绿（`#4CD964`），alpha 按 `0.40 + 0.60*wave`（约 `0.40..1.0`）正弦柔和呼吸明暗，非充电立即恢复不透明。呼吸节奏沿用 `mChargeAnimTime` 推进与 1.5 秒状态轮询，不碰充电硬件寄存器。

#### 11.21.3 真机验证与产物

- 真机热挂载后截图 + 2.5 倍放大裁剪验证：当前放电 `26%` 时右上角显示 **`13:49  [Wi-Fi]  26%  [横电池图标(约1/4电芯)]`**，外壳边缘锐利无锯齿、正极触点完整、位置与字号对齐，消失问题彻底解决。因测试时充电器仍未恢复输入，充电绿色呼吸态受 `Charging` 精确门控（代码已就位）。
- 定制 ES：`es-custom` 提交 **`b9f60b90243e4bbe798e4dfcdf009010608c3683`** 的 `build-es-custom` run **`52910777153`** 全绿（artifact `es-custom-bin` ID `18306514163`）。二进制大小 **10,625,072 B**，sha256 **`1a1bd06032e87d5d2ac36722893fb4f8cedf4c883aa23bb61c7a51b741fe2411`**（`PATCHED_ES_SHA256` 已同步）。主题配置 `common.xml` 与新二进制同 commit 入 `main`。
- `main` 提交 **`28cc468`**（`28cc46832e40ab0826bc457852fddcc684a60da0`），`rocknix.yml` **run `52911396423`**（https://github.com/kesry-mobile/v168-ci/actions/runs/52911396423）**全绿 completed/success**：
  - Artifact `v168-rocknix`：**ID `18308013135`**（https://github.com/kesry-mobile/v168-ci/actions/runs/52911396423/artifacts/18308013135）
  - `v168-rocknix-rootfs.simg`：**2,250,905,584 B**，sha256 `3ca56d3db2e3ef9d22f52a17dfb59fe65d8af8f434afd36823395e82d908bae2`
  - `boot-rocknix-v168.img`：**10,936,320 B**，sha256 `f372deb7a28437d921676399a22d86b674293bb9adcff5de45529f454894f458`
- 手机当前单层 `mount --bind` 运行同一二进制（sha 已核对一致），停浅色干净首页（电池图标正常显示），背光 8、音量恢复 6% 低音量不静音、`/tmp` 测试文件清空；**手机电池仍在放电（已降到 26%），仍建议用户立即拔插紧充电线或换 5V/2A 墙充恢复充电输入**。

### 11.22 2026-12-31 滑条触屏拖动、用户=全部模拟器（取消空库磁贴、所有游戏排除工具）、右上角翻页重做与切换合集搜索

#### 11.22.1 设置/滑条触屏修复（音量、亮度控制条可点按拖动）

用户反馈「音量、亮度控制条用手滑动去设置，之前试过不行」。真机实测确认：原版 `SliderComponent` 的 `hitTest` 只在**按中小圆点**时才算命中，点/拖轨道全无反应；且 `onMouseMove` 的换算写成 `mMin + ratio * mMax`，对非 0 起点滑条（亮度 5~100）有偏差。修改 `es-core/src/components/SliderComponent.cpp/.h`：
- `hitTest`：整条轨道（`lineLength + knob/2` 范围，纵向放宽 ±12px 近整行高度；右侧数值文字区不触发）都算命中；
- `onMouseClick` 按下即 `setMouseCapture` 并先按点击位置跳值（点哪跳哪），之后可连续拖动；松开释放捕获；
- `onMouseMove` 改为 `updateValueFromMouse(x)`：线性映射 `mMin + ratio * (mMax - mMin)`，并按 `mSingleIncrement` 吸附步进（亮度 5%、音量 1%）；AUTO 档位仍按最左端进入。
- 真机实测（校准绝对指针）：屏幕亮度点轨道 1→8（8%）、轨道拖动 8→11、圆点拖动 11→3；系统音量点轨道→35%、拖动→84%，测试后恢复 **6% 不静音**。亮度按用户要求调到 10% 档：本机 `max_brightness=13`，写 **1/13≈7.7%**（最接近 10%，2/13 为 15.4%）。

#### 11.22.2 设置页收尾清理（空硬件分组、重复入口、网络信息分组名、LED 隐藏、开发人员选项保留）

- 「设置 → 系统 → 系统设置」：Switch 模式下隐藏重复的「系统信息（CPU/GPU）」行（根页「系统 → 系统信息」已有）与 HARDWARE 里的「屏幕亮度」滑条（根页「屏幕亮度」已有）；隐藏后 V168 的「硬件」分组为空，改为 Switch 模式下不再显示空分组标题（`DISPLAY MODE` 多显示模式设备时才补分组）；由于设备无 LED，`DEVICE_*_LED*` 相关四块（关闭电源 LED / LED 颜色 / LED 亮度 / 摇杆 LED 颜色）在 Switch 模式下全部隐藏（这些块原本由设备环境变量控制）。
- 「用户界面高级设置」：Switch 模式下隐藏 APPEARANCE 分组（主题集 / 主题配置）与「屏保设置」行（根页已有「主题」「睡眠与屏保」），保留控制选项、显示选项、列表选项、图标选项。
- 「系统」：去掉与首页电源菜单重复的「退出菜单」入口（系统分类只剩 5 行：系统信息、更新和下载、系统设置、用户界面高级设置、USB OTG 模式）。
- 「网络设置」：首分组标题由上游中文误译的「系统信息（CPU/GPU）」（`INFORMATION`）改为 Switch 模式显示 **「网络信息」**。
- **「前端开发人员选项」保留**：先按「调试项」隐藏，用户明确要求「这个保留」，已撤回隐藏——「系统设置 → 高级设置选项」仍有 前端开发人员选项 / 安全性保护 / 系统管理与重置（真机截图复核）。

#### 11.22.3 用户（合集）= 模拟器账号；取消空库 6 张应用磁贴；「所有游戏」只显示真正的游戏

用户三问后定稿（「本来是游戏的位置，为什么会有这些卡片？」「为什么没有用户（合集）？不应该是对每个模拟创建一个用户吗？一个模拟器的游戏都放到同一个模拟器下面」「所有游戏只显示真正的游戏，工具只从工具与 Port 进」「取消空库」「一个用户相当于一个合集，合集入口不单独做」）：
- **用户 = 一个模拟器 = 一个合集**：`UIModeController::LoadEmptySystems()` 在 Switch 模式恒为 true（`Settings::LoadEmptySystems() || SwitchUI::active()`），ES 会加载全部机种（`es_systems.cfg` 126 个配置）；`SystemData` 构造时对空机种在 Switch 模式下**不加载主题**（避免 120+ 套主题拖慢启动，实测启动 ~11s 与之前相当）；`loadActiveCollectionTiles` 对空模拟器直接返回不加载主题。`mHomeCollections` 改为**全部可见非合集模拟器**（排除 tools/music/musicplayer/imageviewer/screenshots/videos/pico-8/pico8/mplayer/moonlight 等非模拟器系统），不再把 auto/custom 合集当用户、也不做单独「所有游戏/合集」入口；有游戏的模拟器排前面、其余在后（同组内保持 ES 系统顺序），头像按 `i % 6` 重新分配；默认账号 = 第一个有游戏的模拟器（都没有则第一个，空库时为 BBC Micro）。真机「切换合集」列表列出约 120 个模拟器用户（BBC Micro/Amstrad CPC/Macintosh/iOS/Arcade/Daphne/MAME/Final Burn Neo…）。
- **取消空库 6 张应用磁贴**：`buildSwitchHome` 里「mHomeTiles 为空时摆 6 彩色应用磁贴」的兜底整段删除；无游戏时首页只保留顶栏（头像 + `当前：<模拟器>`、时钟/Wi-Fi/电量）+ 底栏 6 圆 + 底部细线，游戏排留空；`renderSwitchHome` 无选中项时标题/副标题清空（不再显示旧版 `Nintendo Switch` 占位标题），`getHelpPrompts` 空账号时不再显示 `[+ 选项] [A 开始]`。
- **「所有游戏」只显示真正的游戏**：`CollectionSystemManager::includeFileInAutoCollections` 在 Switch 模式下排除 tools/music/musicplayer/imageviewer/screenshots/videos/mplayer/moonlight 系统与 PICO-8 的 0 字节 `Splore` 启动器占位（PICO-8 卡带仍算游戏）。真机验证：空库时「所有游戏」为 **0 款** + 空态卡片「暂无游戏 / 把游戏 ROM 放进 /storage/roms 对应机种文件夹」（入口仅快速搜索 Y/底栏搜索）；临时放 `/storage/roms/nes/TestGame.nes` 后：「所有游戏」只剩 **TestGame [nes]**（工具 19 项、Splore 都已排除），首页默认用户自动变为 **「当前：Nintendo Entertainment System」** 且 `TestGame` 显示在该用户名下；删除测试 ROM 并重启界面后恢复空库空白首页（`当前：BBC Micro`）。
- 说明：工具/Port 仍从底栏「工具与 Port」（tools 网格 17 款）进入；「收藏」仍走底栏红心进收藏夹；这些不属于用户账号。

#### 11.22.4 网格右上角翻页重做（用户反馈「右上角设计的这么丑吗？」）

原「所有游戏/工具/模拟器」网格右上角是 `共 N 款` + 两个深色胶囊按钮 `<` `>` + `1 / 1`，空列表也显示翻页，被用户指出难看。改为：
- 去掉胶囊底，翻页箭头改为干净的 chevron 文字（可用 = 正文色，不可用变淡 `#B8BAC2`/`#676973`）；
- **单页 / 空列表不显示翻页控件**（`totalPages > 1` 才显示），「共 N 款」在无翻页时右对齐到标题栏右边缘（`0.945W`），有多页时仍停在 `0.78W` 让位给翻页组；
- 触屏翻页热区只在多页时响应（`switchGridPageCount() > 1`）。
- 真机验证：工具网格 17 款 2 页 → `共 17 款  <  1 / 2  >`（干净箭头）；所有游戏 1 款 → `共 1 款`（右侧对齐、无翻页）；空库 → `共 0 款`。

#### 11.22.5 「切换合集」用户列表加搜索过滤（用户要求「当前界面，加一个搜索」）

现在用户列表有约 120 个模拟器，滚动很长。在 `GuiSwitchCollectionPicker` 顶部加一行 **「搜索」**（右侧显示当前关键词 `搜索：xxx`，空时提示 `点这里搜索模拟器`）：
- 点击该行 → 打开 `GuiTextEditPopupKeyboard`（标题「搜索模拟器」，预填当前关键词）→ 输入后按 ✓/START 确认：关闭旧选择页并按关键词重开过滤后的选择页；
- 匹配规则：按用户显示名（如 `Nintendo Entertainment System`）、系统名（如 `nes`）、fullname 做**小写子串匹配**（大小写不敏感）；空关键词 = 全部；
- 无匹配时显示行「没有匹配的模拟器，点上方「搜索」修改关键词」，光标落在顶部搜索行；有关键词时搜索行右侧用强调青色显示 `搜索：nes`；
- OSK 的「重置」按钮回调空串 → 清空关键词回到完整列表；「取消」回到原过滤列表；
- 过滤后光标默认落在当前激活用户（若在结果里）否则第一个匹配；点任一结果行即切换该模拟器用户并关闭选择页回首页。
- 真机验证：点搜索行 → OSK 输入 `nes` → 结果 Nintendo Entertainment System / NES (Hacks) / Super Nintendo / Super Nintendo (Hacks) / Super NES MSU-1 / Genesis / Genesis (Hacks)（Genesis 含子串 `nes` 也会匹配）；「重置」清空回完整列表；输入 `suorer`（测试误打）显示无匹配提示行；输入 `super` 得 7 项，点第一项 `Super Cassette Vision` → 选择页关闭、首页头像与 `当前：Super Cassette Vision` 同步切换。

#### 11.22.6 充电恢复确认、亮度/音量状态

- 用户恢复供电后设备已正常充电：`battery status=Charging online=1`，充电电流 `current_now +343→+555mA`，`ncp1854 status=Charging online=1 input_current_limit=1800000`，`usb-charger-0 online=1`，电量从 1% 升到 38%（测试结束时）。此前 11.20.3 记录的「CHRDET=0 不充电」为物理线材/充电头问题，换好供电后即恢复。
- 充电呼吸特效实测生效：连续三帧右上电池绿色亮度均值 0.498 → 0.461 → 0.386 连续变化（正弦 alpha 呼吸）；非充电态恢复不透明。
- 亮度 1/13（约 7.7%，最接近用户要求的 10%）；测试结束后音量恢复 6% 不静音。

#### 11.22.7 定制 ES 与最新全绿镜像产物

- 定制 ES：上游 `dbeda55f43e124463ee61246563dfdfa67a87423` + `es-custom` 分支最终提交 **`bee4020e32e24449042b63a10c23eba1162caf5b`**（`build-es-custom` run `52978068966` 全绿，artifact `es-custom-bin` ID `18334033844`，sha256.txt 与 ELF 核验通过）。
  - 二进制大小 **10,625,072 B**，sha256 **`a804df2132877963b373218d097bab1615e0e7842c65f7abc122e8de177f308b`**（与 `rocknix/prebuilt/emulationstation`、`build-rootfs.sh` `PATCHED_ES_SHA256` 一致；rootfs 构建强哈希断言通过）。
  - 本轮 `es-custom` 提交链：`c9881d2`（滑条+隐藏空硬件分组/开发人员选项）→ `7bf5486`（用户=全部模拟器/取消空库/所有游戏排除工具/保留开发人员选项）→ `4005399`（排除 PICO-8 Splore）→ `3c2a79b`（右上角翻页重做）→ `bee4020`（切换合集搜索）。途中 `52972960652`/`52974000438`/`52975302287` 均为同类验证用绿 run。
- `main` 提交 **`911d4f6`**（`911d4f6e97313be88d71990bdd878781561f5b59`），`rocknix.yml` **run `52979770330`**（https://github.com/kesry-mobile/v168-ci/actions/runs/52979770330）**全绿 completed/success**：
  - Artifact `v168-rocknix`：**ID `18335848640`**（https://github.com/kesry-mobile/v168-ci/actions/runs/52979770330/artifacts/18335848640）
  - `v168-rocknix-rootfs.simg`：**2,250,909,680 B**，sha256 `ec70199efa302d3eafe39e5ff1270e5208f85be7e730f800e9d284aa68102a76`
  - `boot-rocknix-v168.img`：**10,936,320 B**，sha256 `e90b0595e02d008996f7ef0f4247ee6dfaeaac2d464ca49d488a6949f20252e2`
- **当前手机状态**：单层 `mount --bind` 热挂载运行与入包完全相同的二进制（`/proc/<pid>/exe` sha256 已核对一致），停**深色空白首页**（顶栏头像 + `当前：BBC Micro`、时钟/Wi-Fi/电量，游戏排留空，底栏 6 圆），背光 1/13（≈7.7%），音量 6% 低音量不静音，电池充电中 38%，测试脚本/临时 ROM/截屏已清理；永久固化只需 `fastboot flash linux v168-rocknix-rootfs.simg`（不清 `/storage`）。
- 本轮另清理了工作区 `temp/` 目录（按 README「临时文件一律放 temp/，用完即清」约定：删掉全部临时补丁、下载的二进制、worktree 与参考源码快照）。

### 11.23 2027-01-01 OTG 手柄排查：NCP1854 OTG 故障丢 5V（鼠标能用→换手柄枚举不了）+ xpad 补发 XUSB 启动包

用户报「OTG 接 USB 鼠标正常，换 USB 手柄（ShanWan Q34，`045e:028e`）又无效；拔掉 OTG 后充不了电」。排查下来是**两个独立问题叠加**，都已定位并修（内核 `v168-rocknix-7.0.10` 提交 `101e4319c` + `6e22c585c`，CI run `52996894581`）。

#### 11.23.1 「拔掉 OTG 充不了电」：不是驱动问题，是接充电器时接触/反复插拔的抖动

- 23:14:38 拔掉 OTG 适配器：`usb 1-1: USB disconnect` → `ncp1854: OTG boost disabled` → `charger re-armed after OTG (status=0xc0 state=12)` → `V168-OTG core reset ...` → `V168-OTG device re-arm ...` → `state otg configured -> off`；角色正常回 `device`（`role=device force_role=auto id_level=1`），升压已关、充电重新使能。
- 23:14:54–23:15:09 芯片连续三次「`charger plugged in` → 1~4 秒后 `charger unplugged`」抖动（每次硬件都报 `chip lost its configuration (CTRL2=0x16), re-initialising`），23:15:09 第三次后稳定为 `port dcp: input limit 1800000 uA`。
- 之后实测：`battery status=Charging`、`charge_now` 690000→736000（mAh）、电流 0.29~0.58 A、电量 29%→32%，界面截图右上角 31% 绿色充电电池图标。即 **OTG 拔出后充电是自动恢复的**，中间 15 秒不充是充电线/插头接触（或用户反复插拔）导致；`musb-mtk: device session never became valid` 是 host 切回 device 后 20 秒内等不到 USB 主机来枚举（接的是充电器，不是电脑），与充电无关。
- 以后遇到「插上充电器没反应」先看 `journalctl -k | grep ncp1854`：`plugged in` 后很快 `unplugged` = 线/插头接触；一直停在 `state otg configured` 而没有 `charging enabled` 才是 OTG 切换的驱动问题。

#### 11.23.2 「鼠标能用、换手柄无效」的直接原因：NCP1854 进 otg fault 后把 5V 升压关了（内核 `101e4319c`）

- 现象：23:46 鼠标（`1EA7:0066 2.4G Mouse`）在 OTG 上正常枚举（HID + input 节点）；23:46:12 拔掉鼠标后 `ncp1854` 进 `otg fault`、`usb_otg_vbus` 变 `disabled`；23:48:17 插手柄时内核只打印 `usb 1-1: new full-speed USB device number 15 using musb-hdrc` 就没下文（正常应接 `input: Microsoft X-Box 360 pad`），总线上没有任何设备——**没有 5V 谁插上都不枚举**，鼠标同理。
- 根因（`drivers/power/supply/ncp1854_charger.c`）：
  - 主机模式下 VBUS 是芯片自己升压出来的 5V，PMIC `CHRDET` 与芯片 `VIN_SNS` 都会看到它 → `ncp1854_update_port()` 把自家升压记成「charger plugged in」并在 5 秒后分类成 `port dcp`（输入限 1.8A）。日志实证：23:49:55 `charger plugged in, classifying the port`、23:49:57 `port dcp: input limit 1800000 uA`，此时 `usb_otg_vbus=enabled`、主机模式、手柄已枚举。
  - 设备拔掉 → `CHRDET` 掉 → `charger unplugged` → 芯片 latch 到 `otg fault`（`regmap 0x00=0xf0`，`CTRL1=0x15`）；
  - `ncp1854_check_and_recover()` 把 `STATE_OTG_FAULT` 当不健康：连续 8 次「修复」，每次 `otg_active=false`、清 `OTG_EN`（`CTRL1_OTG_EN`）、`hw_init`、并因 `chg->vbus` 仍为真而重新使能充电——等于把主机端口唯一的 5V 源关掉；8 次后放弃（`charger still unhealthy (otg fault) after 8 repairs, leaving it alone until the next plug event`）。此时 regulator core 仍认为 `usb_otg_vbus` 处于 enabled（是驱动在背后清了 `OTG_EN`），不会再调 enable，端口就一直没 5V，**直到切一次角色**（`force_role=device`→`auto` 触发 `otg_disable`/`otg_enable`；实测 23:49:50 `OTG boost enabled`、`state otg fault -> otg setup`、`charger healthy again after 8 attempt(s)`，23:50:03 手柄枚举成功 `devnum=17`）。
- 修复（`101e4319c`，`otg_active` 期间不再把 VBUS 当充电器、不再走「清 OTG_EN」式修复）：
  - `ncp1854_otg_enable()`：进主机模式先清 `vbus/vbus_since/port_type/enum_trusted`；
  - `ncp1854_update_port()`：`otg_active` 直接返回（不再产生 `charger plugged in/unplugged` 与 DCP 分类）；
  - `ncp1854_update_full()`：升压期间保持 full latch 不变；`ncp1854_converge_after_otg()`：升压期间不跑；
  - `ncp1854_check_and_recover()`：`otg_active` 时只有 `OTG_SETUP/OTG_UNCONF/OTG_CONF` 算健康；其余状态在 8 次预算内**重新武装升压**——第一次写 `OTG_EN` 0→1 边沿，仍不行再 `CTRL1_REG_RST`+`hw_init`+`OTG_EN=1`（即 `otg_disable`/`otg_enable` 的退出重入序列），不再清 `OTG_EN`、不再开充电；恢复后打印 `OTG boost healthy again after N re-arm(s)`，放弃时打印 `OTG boost still not running (...) after 8 re-arms`；
  - `poll_work()`：升压期间 1 秒轮询（原来无 VBUS 时 5 秒），及时发现芯片 latch。

#### 11.23.3 剩下的问题：手柄枚举正常但一个输入报告都不发（内核 `6e22c585c`）

- 23:50 之后（5V 正常、`devnum=17`、`1-1:1.0 -> xpad`、`/dev/input/event3` = `Microsoft X-Box 360 pad`）实测：
  - 主机硬件端点状态正常：hw ep7（EP1 IN）`RXCSR=0x1020`（`REQPKT=1` + `DISNYET`）、`RXMAXP=32`、`RXTYPE=0xb1`（interrupt/FS/ep1）、`RXINT=1`、`RXFUN=17`、`RXCOUNT=0`；`RXTOG=0`、`RXTOGEN=0xfffe`（期望 DATA0）；`busctl ep7 RXFUN=17`；`DevCtl=0x5d`（host + FS 设备在线）；
  - `musb-hdrc` 中断计数 4 秒不动（112854→112857 只多了 3，来自控制/描述符读），`RXTOG` 保持 0 → **设备一次数据包都没发过**（对 IN 一直 NAK）；`evtest` 0 事件（ES 独占/停 ES 都一样）；
  - 控制端点通：`0xC1/0x01 wValue=0x100 len=20` 返回 20 字节 `0014fff7ffffc0ffc0ffc0ffc0ff000000000000`；LED/震动 OUT 包与 `0x21/0x09` SET_REPORT 均返回成功；
  - 鼠标在同一条主机中断 IN 通路上正常（`usbhid` + input 节点）→ **不是 MUSB/OTG 主机通路问题**；
  - 设备描述符：`bMaxPower=500mA`、接口 `class=0xff/subclass=0x5d/proto=0x01`、两个端点 `0x81` interrupt IN（32B，1ms）+ `0x02` **interrupt OUT**（32B，1ms）。注意 OUT 端点是 EP2 且为 interrupt：xpad 的 `ep_irq_out` 取 endpoint[1]（`0x02`），`usb_sndintpipe` 正常；之前排查脚本用 `USBDEVFS_BULK` 往 EP2 发包（musb 会把该端点配成 bulk：`ep2 TXTYPE=0xb2`），与 xpad 走的中断 OUT 不完全一样。
- 关键对照：历史唯一一次出按键事件（2026-12-29 22:36 `BTN_SOUTH`/`BTN_EAST` = 304/305）恰好发生在用 usbfs 发过「LED 亮灯 `01 03 06` + 震动 off `00 08 00*5` + control SET_REPORT」并重绑 `xpad` 之后；而本机 `xpad` 的 `CONFIG_JOYSTICK_XPAD_FF`/`_LEDS` 都没开，**除 magic 厂商读（`0xC1/0x01 wValue=0x100`）外从不发任何输出报告**；Windows 的 XUSB 驱动则一连接就发 LED/震动这类初始化包。
- 修复（`6e22c585c`）：
  - `arch/arm64/configs/v168_defconfig`：打开 `CONFIG_JOYSTICK_XPAD_FF=y`、`CONFIG_JOYSTICK_XPAD_LEDS=y`（`LEDS_CLASS=m` 与 `JOYSTICK_XPAD=m` 满足 Kconfig `LEDS_CLASS=y || LEDS_CLASS=JOYSTICK_XPAD` 的条件）；
  - `drivers/input/joystick/xpad.c`：新增 `xpad_send_360_startup()`（ROUND 208）——`XTYPE_XBOX360` 的 `xpad_start_input()` 在 magic 厂商读之后，复用 xpad 自己的 `out_packets`（LED 槽 + FF 槽）经中断 OUT 端点依次发 LED 常亮 `01 03 06` 与震动 off `00 08 00 00 00 00 00 00`（先 LED 后震动，`last_out_packet = XPAD_OUT_FF_IDX`）；未开 FF/LEDS 编译时函数为空，其它 xtype 行为不变；真手柄只需忽略这两包。
- 待真机验证（写这份记录时手机已离线，没能读到 00:04「按了」之后的 `evtest` 日志）：
  1. 刷新包后插手柄：`/sys/class/leds/xpad0/` 应出现（LED 常亮），`evtest /dev/input/event3` 按 A/B/摇杆应出事件，ES 里手柄可用；
  2. 鼠标拔掉再插手柄：5V 不再掉；`journalctl -k | grep -E "ncp1854|OTG boost"` 应只看到 `OTG boost faulted ... re-arming` / `OTG boost re-armed` / `OTG boost healthy again`，不再有主机模式下的 `charger plugged in` / `charger repair`；
  3. 若仍无输入：用含 `usbmon` 的新内核抓 EP1 IN 的 URB 状态，并验证 toggle 假设（把 `RXTOG` 的 ep1 位改成 1 即期望 DATA1，看是否来包）。

#### 11.23.4 CI 产物（run `52996894581`，v168-ci `main` `035f1e5`，内核 `6e22c585c`）

- `rocknix.yml` **run `52996894581`**（https://github.com/kesry-mobile/v168-ci/actions/runs/52996894581）**全绿 completed/success**（16:10:05Z 起、16:34:55Z 完；kernel job `164093148435`、rootfs job `164098639395`）：
  - Artifact `v168-rocknix-kernel`：**ID `18342124544`**（16,707,970 B）：`kernel-info.txt` 的 `kernel_commit=6e22c585ce9f7d1298dac81d325b968f728dd074`；`kernel.config` 有 `CONFIG_JOYSTICK_XPAD=m`、`CONFIG_JOYSTICK_XPAD_FF=y`、`CONFIG_JOYSTICK_XPAD_LEDS=y`、`CONFIG_INPUT_FF_MEMLESS=y`、`CONFIG_USB_MON=m`；`modules.tgz`（292 个模块）里 `xpad.ko`、`ncp1854_charger.ko` 确为新源码编译（`xpad.ko` 含 `led_classdev_register`/`input_ff_create_memless` 符号引用，`ncp1854_charger.ko` 含 `OTG boost re-armed (attempt %u): state %s (status %#x)` 等新字符串），`xpad.o`/`ncp1854_charger.o` 编译无 warning、`kernel-build.log` 0 error。
  - Artifact `v168-rocknix`：**ID `18344062271`**（2,258,858,170 B zip）：
    - `boot-rocknix-v168.img`：**10,936,320 B**，sha256 `75494effbf978ee9a66612dcd9bb3e5bbf396cf4817d816b4df75de9e158b76a`（已下载本地 `sha256sum` 核对）
    - `v168-rocknix-rootfs.simg`：**2,250,926,064 B**，sha256 `ce2ccd01002c8dbada578793a9659dac8ce78e80ac91ff4d2764bcc322219778`
    - `initramfs.cpio.gz`：2,891,809 B，sha256 `5d9627e12af0ebefb2588e3f4f32cc14e1c4824d447bd4a99112335117e90e35`；`SYSTEM` 2,231,230,464 B sha256 `b4f2891a3141bce371c319b08f58d50e5bf7a563b1010150a73cbf376f4d958a`
- 刷法：`fastboot flash boot boot-rocknix-v168.img` + `fastboot flash linux v168-rocknix-rootfs.simg`——**boot 与 rootfs 必须同刷**：`xpad.ko` / `ncp1854_charger.ko` 是内核模块、在 rootfs 的 SYSTEM 里，只刷 boot 不生效；刷 `linux` 分区不清 `/storage` 用户数据与已存设置。

#### 11.23.5 调试通道备忘

- `usbmon.ko`：内核 `a3bd8fd5d` 起 `CONFIG_USB_MON=m`（不默认加载）；run `52986622038` 的 `v168-rocknix-kernel` artifact 里已有 `7.0.10+/kernel/drivers/usb/mon/usbmon.ko`，但当时手机跑的内核（`f0449f22d`）没编 `USB_MON`，`insmod` 报 `Unknown symbol usb_mon_register / usb_mon_deregister`；要抓 USB 包需刷新内核。
- 手动恢复 OTG 5V（修复内核之前/应急）：`echo device > /sys/module/usb_conn_gpio/parameters/force_role; sleep 2; echo auto > /sys/module/usb_conn_gpio/parameters/force_role`（触发 `otg_disable`/`otg_enable`，清 `otg fault` 并重新使能升压，实测有效）。
- 读 MUSB 端点寄存器：`/dev/mem` 映射 `0x11200000`（`O_RDWR`，因为要写 INDEX `0x0e` 选端点），`0x16` RXCSR、`0x14` RXMAXP、`0x1c` RXTYPE、`0x1d` RXINT、`0x18` RXCOUNT、`0x1a` TXTYPE、`0x1b` TXINT、`0x12` TXCSR；toggle 寄存器 `0x80` RXTOG、`0x82` RXTOGEN、`0x84` TXTOG、`0x86` TXTOGEN；busctl `0x480+8*ep`（TXFUN/RXFUN）。读回后把 INDEX 恢复原值。

### 11.24 2027-01-02 隐藏 controllerActivity 手柄活动图标 + 网格翻页箭头改 Switch 风格 chevron 图标

用户要求：「阅读README，维护好文档。你先了解仓库最近的更新，然后在当前界面截图，右上角最左边那个手柄图标，可以去掉了，我们换成switch风格的UI了，这个不需要了，还有，那个 > 这种换成switch风格，这个太丑了」。

#### 11.24.0 动手前的仓库现状核对

- `main` 已到 `efc9750`：期间其他窗口完成 **11.23 / 第 155 条**（OTG 手柄排查：NCP1854 otg fault 丢 5V + xpad 补发 XUSB 启动包，内核 `101e4319c`/`6e22c585c`）与 **第 156 条**（咪咕手柄改为绑定设备列表、设备详情/立即重连、RFCOMM 连接三处修复；`es-custom` 到 `d680430`），并新增 **README 7.3 推送规则：只允许直连 `https://github.com/<repo>.git`，禁止任何第三方代理/镜像推送**（直连失败先重试、再 `http.version=HTTP/1.1`、再查网络/DNS/TLS）。
- 本轮 `es-custom` 补丁基线 = 远端 `d680430` 累计补丁（含 11.22 全部与咪咕改动），在此之上仅改翻页箭头；推送按 7.3 执行：直连两次报 `GnuTLS recv error (-110)` / `send-pack: unexpected disconnect` 后，改用 `git -c http.version=HTTP/1.1` 直连推送成功（全程未走代理）。

#### 11.24.1 去掉右上角的「手柄活动」图标（主题 `controllerActivity`）

- 截图确认手机当前在 **Tools 网格**页，右上角从左到右是 **小手柄图标 + 共 17 款 + ‹ 2 / 2 ›**。手柄图标来源不是网格代码，而是主题 `_inc/components/common.xml` `<view name="screen">` 的 **`controllerActivity`**（`_inc/icons/s2/controller.svg`，`pos 0.5 0.06`、`size 0.22 0.04`、右对齐，右边界 `0.72W`≈921px，与截图图标位置吻合）——ES `Window` 层的 `ControllerActivityComponent` 默认 `ShowControllerActivity=true` 时全屏绘制已连接手柄的活动图标（`Window::render` 在 GUI 之后画；`ControllerActivityComponent::render` 开头 `if (!isVisible()) return;`）。
- Switch HOS 顶栏没有这个图标，且我们现在是 Switch 风格 UI，直接**在主题里加一行 `<visible>false</visible>`** 隐藏整个 `controllerActivity`（`GuiComponent::applyTheme` 对 `ThemeFlags::VISIBLE` 读 `visible` 并 `setVisible(false)`），**纯主题改动、不用重编译 ES**，也不影响其它主题。
- 真机验证时发现：手机已刷入新 rootfs（`/` 是只读 squashfs，`/storage/.config/emulationstation/themes/New-Switch2` 已是指向 `/usr/share/themes/New-Switch2` 的软链，开机 quirk 会删除实体目录再重链）。为热测主题改动，临时把该软链换成 `/storage` 下的实体副本并写入新 `common.xml`（刷入新包开机后 quirk 会自动删实体目录并重链到新 `/usr/share` 主题）。

#### 11.24.2 翻页箭头从 ASCII `<` `>` 换成 Switch 风格 chevron 图标

- 11.22.4 把翻页按钮从深色胶囊改成了 ASCII 字符 `<` `>` 文字（24px Noto），用户反馈「那个 > 这种换成 switch 风格，这个太丑了」。改为与设置行右侧箭头**同一套 Switch 风格 chevron 图标**：`ThemeData::getMenuTheme()->Icons.arrow`（即 `resources/arrow.svg`，白色细 chevron；右箭头正常，左箭头 `setFlipX(true)` 水平翻转）。
- 实现（`BasicGameListView.cpp/.h`）：
  - `BasicGameListView.h`：`mGridPageBtnBg`/`mGridPageBtnTxt` 两个成员替换为 `std::vector<std::shared_ptr<ImageComponent>> mGridPageArrows;`；
  - `BasicGameListView.cpp` 增加 `#include "ThemeData.h"`；`buildSwitchGridUi` 里创建 2 个 ImageComponent（`onShow()`、`setImage(Icons.arrow)`、`setColorShift(SwitchUI::text())`、`setAllowFading(false)`，左箭头 `setFlipX(true)`）；
  - `renderSwitchGrid`：按 SVG 比例算尺寸（高 `H*0.033f`≈23.8px，宽 = 高 × 12.165/21.921 ≈13.2px），在既有翻页热区 `v168GridPageButtonRect` 内居中；可用 = `SwitchUI::text()`、不可用 = 浅 `#B8BAC2`/深 `#676973`；翻页热区/分页逻辑不变（仍是单页/空列表隐藏翻页、多页才响应点击）。
- 真机验证：热挂载新二进制 `3599518e…` 后打开工具网格两页截图——右上角变为 `共 17 款  ‹ 1/2 ›`：**小手柄图标已消失**，左右箭头为 chevron 图标（1/2 页右箭头亮、左箭头暗；2/2 页左箭头亮、右箭头暗）；当前手机处于浅色主题（`subset.color-scheme=light`，由用户/其他窗口设置，本轮未改动），浅色下图标跟随文字色正常。工具网格自带 17 项、2 页的翻页仍可用（点右箭头从 1/2 翻到 2/2）。

#### 11.24.3 产出入包与 CI

- 定制 ES：`es-custom` 提交 **`9e7d23261f0f888a7614504790496adf9dc11e92`**（`build-es-custom` run `53163619140` 全绿，artifact `es-custom-bin` ID `18410867874`，CRC32 + `sha256.txt` 核对通过）；二进制 10,625,072 B，sha256 **`3599518e37b255329565502078eecb45328edcb635a575abd47dcf34f381b114`**（与 `rocknix/prebuilt/emulationstation`、`build-rootfs.sh` `PATCHED_ES_SHA256` 一致）。
- `main` 提交 **`d86c49d`**（`d86c49d16daa385d0801a34969597fbc116fc600`，含主题 `common.xml` 的 controllerActivity 隐藏 + 新二进制 + ES 哈希），`rocknix.yml` **run `53164425096`**（https://github.com/kesry-mobile/v168-ci/actions/runs/53164425096）**全绿 completed/success**：
  - Artifact `v168-rocknix`：**ID `18411977998`**
  - `v168-rocknix-rootfs.simg`：**2,250,926,064 B**，sha256 `3c0b61bb1994646eba365ed0952e560b9e732f1c0a242cfc1163a758c94219bb`
  - `boot-rocknix-v168.img`：**10,936,320 B**，sha256 `93ac9ff16450b12319a0fd16aae91313d78cb5f8f2093e046ad1a92bbd842753`
- 手机当前：热挂载运行同哈希二进制（`/proc/<pid>/exe` 已核对），主题为 /storage 临时实体副本（含 controllerActivity 隐藏）；永久固化只需 `fastboot flash linux v168-rocknix-rootfs.simg`（不清 `/storage`；开机 quirk 会把主题软链指向包内新主题，含本次 controllerActivity 隐藏改动）。

### 11.25 2027-01-02 摇杆死区降低 + 方向键按住连发（首页/网格/咪咕页/打字键盘）

用户反馈「咪咕手柄左摇杆系统响应很慢」「长按上下左右只触发一次、不会一直跳过去」「打字界面还是没效果」。
实测确认两个原因：① ES 的轴死区过大（`InputManager.h` 的 `DEADZONE = 23000`，约满量程 70%），轻推/中推摇杆不触发；
② 自定义 Switch 首页/底栏、5x2 封面网格、咪咕页以及打字键盘（OSK）的导航只在越过阈值那一刻处理一次，没有按住连发。

#### 11.25.1 改动（`es-custom` 分支）

- **死区**：`es-core/src/InputManager.h` `DEADZONE` 23000 → **12000**（约 37%），只在 ES 界面生效，不影响 RetroArch 游戏内摇杆。
- **首页/底栏**（`SystemView`）：按住左/右方向（摇杆、十字键、键盘走同一入口）初延迟 350ms，之后每 120ms 走一步；
  松开或按其它键停止。仅在首页软件排/底栏焦点时连发。
- **5x2 封面网格**（`BasicGameListView`）：按住上/下/左/右连发，到网格边缘停住。
- **咪咕手柄页**（`GuiV168Migu`）：按住上/下连发。
- **打字键盘 OSK**（`GuiTextEditPopupKeyboard`）：新增 `update()` override 与方向输入记录；只在焦点位于键盘网格时
  在键盘网格内连发（350ms 初延迟 + 120ms 步进），到边缘停住，**不绕圈、不跳回文本框**；焦点离开键盘或按其它键即停。

#### 11.25.2 真机验证（热挂载）

- 设备 rootfs 已由其它窗口刷到第 157 条版本（ES `3599518e…`、新 migupad），内核仍是 155 版。
- 通过 SSH 把新 ES 放到 `/storage/.cache/v168-hot/emulationstation`，`mount --bind` 到 `/usr/bin/emulationstation`
  后重启 `essway`（`/proc/<pid>/exe` sha256 核对为 `5e06ce3c…`）。
- 用 uinput 测试手柄实测（期间临时停掉 `v168-migupad` 排除真实手柄干扰，测完恢复）：
  打开快捷搜索键盘后按住右方向，截图显示焦点从 `k` → `l` → 连续跳到行末 ✓（OK）并停住，后续截图不再变化（不绕圈、不跳文本框）。
- 咪咕手柄恢复后在线（ch1、约 17fps、电量 57%）。**这是临时热更新，重启会回到旧版**；永久生效需刷 `v168-rocknix-rootfs.simg`。

#### 11.25.3 产出入包与 CI

- 定制 ES：`es-custom` 提交 **`81f7f56`**（含 `2b967e0` 死区+首页/网格/咪咕页连发、`efaaa14`+ `81f7f56` OSK 连发），
  `build-es-custom` run **`53169247079`** 全绿；二进制 10,625,072 B，sha256
  **`5e06ce3cc8bfb0f20c856309859c0bc25bafa2701de78a16a28f6be078730a80`**，已进 `rocknix/prebuilt/emulationstation` 并更新 `PATCHED_ES_SHA256`。
- `main` 提交 **`545eb69`**，触发 `rocknix.yml` run **`53171501423`**（写文档时仍在运行，结果未核对；内核未改）。

