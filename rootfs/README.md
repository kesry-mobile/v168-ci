# rootfs —— V168（MT6737T）Linux 7.0.10 移植的用户态集成包

本目录是**已跑通的 V168 主线 Linux 移植**（内核 7.0.10，`kernel` 仓库 `v168-7.0.10` 分支）
所配套的 rootfs 用户态成果：自研用户态程序源码、systemd 单元、驱动配置、生产 initramfs
供给脚本、出机软件包清单与三套网络/蓝牙包集。

> **范围**：除"摄像"外的全部用户态集成交付物。摄像（`v168-preview`、camera-flash、
> `mtk-seninf`/`imx219`/`sensor-mclk` 等）仍在推进、尚未完成，按要求**未纳入**本分支。
>
> **不在本目录**：Linux 内核源码与驱动补丁在 [kesry-mobile/kernel](https://github.com/kesry-mobile/kernel)
> 的新分支 `v168-7.0.10`；不改 LK 的启动方式见 v168-ci `docs/7-不改LK启动Linux移植指南.md`。

## 一句话概览

```
boot.img（zimage64 shim + 追加 DTB + 生产 initramfs）
   → 主线 7.0.10 内核（v168-7.0.10 分支）
      → initramfs/init（本目录提供）挂 userdata、loop 挂 rootfs 镜像、供给、switch_root
         → Debian 13 arm64 rootfs（622 个 dpkg 包 + 3 个包集 + 本目录 userspace 覆盖层）
            → systemd：v168-* 单元拉起显示/音频/WiFi/BT/GNSS/电源/USB/按键/日志
```

## 目录结构

```
rootfs/
├── README.md                 本文件（总览、软件清单、复现步骤）
├── userspace/                自研用户态源码 / 脚本 / 单元 / 配置（104 个文件，见下）
├── gnss/                     GPS/GNSS 用户态实现：mnl-re 逆向源码（mnld-lite/ABI 桥/扇出）、udev 规则、部署说明（见 gnss/README.md）
├── initramfs/                生产 initramfs：init + opt/ 供给脚本（23 个文件）
└── packages/                 出机包清单与可安装包集（见 packages/README.md）
    ├── dpkg-packages.tsv     622 个 dpkg 已登记包（name/version/status）
    ├── apt-manual-install.txt  apt 手工追加包列表
    ├── bundles/nmdeb.tgz     NetworkManager 1.52.1 + 依赖（68 debs）
    ├── bundles/bluedeb.tgz   BlueZ 5.82 + 依赖（21 debs）
    └── bundles/wpasupplicant_arm64.deb  wpa_supplicant 2:2.10-24
```

## 出机系统事实（供复现对照）

| 项 | 值 |
| --- | --- |
| 发行版 | Debian 13 (trixie) arm64，`/etc/os-release` |
| 内核 | `7.0.10`（`v168-7.0.10` 分支；`Image` ≈ 23.5 MB） |
| dpkg 登记包 | **622** 个（`packages/dpkg-packages.tsv`） |
| 额外解包的包 | NetworkManager 1.52.1-1（68 debs，`dpkg-deb -x`，不入 dpkg 库）<br>BlueZ 5.82-1.1（21 debs，同样 `dpkg-deb -x`） |
| rootfs 载体 | ext4 镜像（约 1.3 GB），放在 Android `/data/local/tmp/v168-rootfs.img`<br>（或 `/data/v168/rootfs.img`），由 initramfs loop 挂载为 `/`；**镜像本身不入库** |
| 基础构建 | `debootstrap --arch=arm64 --foreign --variant=minbase --include=systemd,systemd-sysv,ca-certificates,busybox-static,iproute2,iputils-ping,nano,less,procps,rsync trixie`（主工程 `tools/mkdebian.sh`） |
| 固件 | 原厂 WMT/WiFi/BT/GNSS 二进制在 `/etc/firmware`（从自带原厂 Android 备份拷入，**不随仓库分发**） |

## userspace/ —— 自研用户态软件清单

`userspace/` 是把移植过程中写/改的用户态文件按主题归档的源码集（**只含源码/脚本/配置/单元，
不含编译产物**；`.ko`、`.aarch64` 等二进制已剔除）。当前出机 rootfs 中运行的版本可能有后续
小修，以设备上的为准；`README` 末尾给出各子目录的去向。

| 子目录 / 文件 | 内容 | 主要去向（rootfs） |
| --- | --- | --- |
| `systemd/` | 单元与配套脚本：`v168-adb2`、`v168-console`、`v168-klog`、`v168-usb-watch2`、`v168-wmt.service`、`v168-bt.service`、`v168-wifi.service` | `/etc/systemd/system/`、`/usr/local/bin|sbin/` |
| `wmt-launcher/v168-wmt-launcher.c` | **原厂 WMT 补丁下载器**（等价 `6620_launcher`）：打开 `/dev/stpwmt`，按 WMT 协议下发固件补丁/配置，必须常驻重试应答 `srh_patch` | 编译为 `/usr/local/bin/wmt-launcher` |
| `wmt-up/wmt-up.c`、`wmt-init.c` | 打开 `/dev/wmtWifi` 注入 WMT HIF/STP 配置并常驻占住 fd；早期初始化工具 | 编译为 `/usr/local/bin/wmt-up`（`wmt-init` 备用） |
| `scripts/v168-wmt-up.sh` | WiFi 厂商半场启动：modprobe → 等 `wmt-launcher` → `wmt-up` → 等 `mt6625_0`（3 次重试） | `/usr/local/bin/v168-wmt-up.sh`（`v168-wmt.service` 的 ExecStart） |
| `scripts/v168-bt-up.sh` | 蓝牙启动：modprobe 4 个模块 → 等 `hci0` → `hciconfig hci0 up` | `/usr/local/bin/v168-bt-up.sh`（`v168-bt.service`） |
| `bt/btup.c` | 20 行静态小工具：直接 `ioctl(HCIDEVUP)` 拉起 hci0（不起 BlueZ 单独测 HCI） | 可选 `/usr/local/bin/btup` |
| `network/`、`networkmanager/` | WiFi power-save drop-in（`99-v168-wifi-powersave.conf`）；`NetworkManager.conf`、安装/回滚脚本、示例连接档案（SSID/PSK 已脱敏为占位符） | `/etc/NetworkManager/...`；由 `nm-install.sh` 安装 |
| `gnss/` | GNSS 用户态**接入层**：`v168-gnssd.service` + `v168-gnssd-setup.sh`/`pipeline.sh`，NMEA 扇出到 gpsd 与 GeoClue；`v168-earlyopen-probe`、监控/验收脚本 | `/usr/local/bin/`、`/etc/systemd/system/`、`/etc/default/gpsd` 等（由 setup 脚本安装）；真正的协议/驱动实现在顶层 `gnss/` |
| `gps/` | `v168-wmt-gps.c`：经 WMT/STP 驱动 GNSS；`v168-gpio-set.c`、`armhf-test/load.c` | 源码（`v168-wmt-gps` 编译后为 `/usr/local/bin/`） |
| `keys/v168-keyd.c` | 按键动作守护：音量键 → 背光/音量，左侧自定义键 → 主页动作；按 input 设备名找节点、自动重挂 | 编译为 `/usr/local/bin/v168-keyd`（`v168-keyd.service`） |
| `touch/` | `99-v168-touch.rules`（去 `ID_INPUT_KEYBOARD`）、`v168-touch.modules-load.conf`、`v168-weston.service`（Weston 自启）、`keys-probe.sh`/`keys-tap.sh` | `/etc/udev/rules.d/`、`/etc/modules-load.d/`、`/etc/systemd/system/` |
| `display/` | `autologin.conf`、`v168-panel.modprobe.conf`、`v168-panel.modules-load.conf`（面板/DRM 模块参数） | `/etc/systemd/system/...`、`/etc/modprobe.d/`、`/etc/modules-load.d/` |
| `audio/` | MT6735/MT6328 ALSA UCM2 配置（`ucm2/MediaTek/mt6735-mt6328/`）；`asound-speaker.conf`（softvol）；`audio-{speaker,earpiece,headphone}-on.sh`、`audio-off.sh`；`v168-volumed.py`（音量键 → PMIC 增益）；`v168-pcmplay.c`、`v168-ctldump.c`、`v168-tfadump.c`；`mic-check/` | `/usr/share/alsa/ucm2/MediaTek/mt6735-mt6328/`、`/etc/asound.conf`（按需）、`/usr/local/sbin|bin/` |
| `power/` | `v168-battguard`（低电量守护）+ unit + `v168-battery.conf`、`v168-watchdog.conf`（systemd 看门狗）、`install-power.sh`、`verify-power.sh` | 由 `install-power.sh` 安装到 `/usr/local/sbin/`、`/etc/systemd/system/`、`/etc/systemd/system.conf.d/` 等 |
| `usb/` | `89-v168-usb-role.rules`、`v168-usb-role-agent.sh`、`v168-usb-role.sh`、`v168-usb-watch2`、`install-usb-role*.sh`、`v168-gpio-read.c`、`v168-i2c-reg.c` | `/etc/udev/rules.d/`、`/usr/local/sbin/`、单元 |
| `sensors/61-v168-sensors.rules` | IIO 传感器 udev 规则 | `/etc/udev/rules.d/` |
| `vdec/vdec-probe.c` | 视频编解码（VDEC/VENC）硬件验证工具源码（约 55 KB） | 可选工具（不常驻） |
| `scripts/` | 其余现场调试/验收脚本：WiFi 诊断/测试、BTIF trace、CONSYS、IRQ probe 等；以及**历史版本**的启动脚本 | 多数是开发期工具，按需取用；不是开机必需 |
| `camera-flash.modules-load.conf` | 摄像闪光灯模块加载（**属摄像，未纳入**） | — |

> 注意：`userspace/` 是开发过程的完整归档，**包含历史调试脚本和若干旧版本**（例如
> `v168-wifi.service` 已被 NetworkManager 取代而 disable；`scripts/boot-*.sh` 是主机侧
> 测试入口，已从本分支剔除）。真正开机启用的清单以
> `systemctl list-unit-files 'v168*'` / `multi-user.target.wants` 为准。

### GNSS 的特殊实现（详见 [`gnss/README.md`](gnss/README.md)）

V168 的 GNSS 位于 CONNSYS（与 WiFi/BT 同块），**内核只做上电 + 原始字节搬运**
（`/dev/gnss0`，STP/BTIF，WMT `func_on(GPS)`），MNL 协议/DSP 固件/NMEA 全在 MTK
**闭源 `libmnl.so`**（ARM32/bionic/softfp）里。用户态方案因此很特别：
`gnss/mnl-re/` 里有自写 `mnld-lite`（proxy 模式）、ABI 桥（`libsoftfpmath` /
`libbionicthr` / `libbionicshim`）、`v168-nmea-fanout`、NVRAM 种子提取与全部逆向/构建脚本；
运行时把闭源库放进 `/opt/armhf` 的 glibc 运行时并用自带 `ld-linux-armhf.so.3` 启动，
NMEA 经 socket（GeoClue）/ pty（gpsd）发布。**`libmnl.so` 与原厂 `mnld` 二进制不入库**，
从自己手机的原厂分区取（步骤见 `gnss/README.md`）。

### 本地编译命令（静态 aarch64）

主工程在 VM 上的构建环境为 `aarch64-linux-gnu-gcc`。带 `-static` 的示例：

```sh
aarch64-linux-gnu-gcc -O2 -static -o v168-wmt-launcher userspace/wmt-launcher/v168-wmt-launcher.c
aarch64-linux-gnu-gcc -O2 -static -o wmt-up           userspace/wmt-up/wmt-up.c
aarch64-linux-gnu-gcc -O2 -static -o v168-keyd        userspace/keys/v168-keyd.c
aarch64-linux-gnu-gcc -O2 -static -o btup             userspace/bt/btup.c
aarch64-linux-gnu-gcc -O2 -static -o v168-wmt-gps     userspace/gps/v168-wmt-gps.c
```

脚本类（`*.sh`、`v168-*-up`、`v168-adb2`、`v168-gadget` 等）是 `#!/bin/sh` 文本，直接安装。
`v168-volumed.py` 依赖 rootfs 里的 `python3` + `evdev`（apt 已装）。
`v168-adb2` / `v168-usb-manager` 等脚本的**当前版本**在 `initramfs/opt/` 里（由 init 安装），
`userspace/systemd/` 里的同名副本是较早一版；以 `initramfs/opt/` 为准。

## initramfs/ —— 生产 initramfs

`init`（约 65 KB，busybox sh）+ `opt/`（22 个供给脚本/单元/源码）。完整说明见
[`initramfs/README.md`](initramfs/README.md)。要点：

- init 挂 `mmcblk0p21`（userdata）→ 依次找 `/mnt/data/v168/rootfs.img`、
  `/mnt/data/local/tmp/v168-rootfs.img`、`/mnt/data/local/tmp/rootfs.img` → loop 挂载 →
  供给（模块、adbd/gc、aux 脚本、`v168-adb2`/`v168-usb-watch2`/`v168-console`/`v168-usb-role-agent.sh` 等）→
  `switch_root` 到 Debian；
- 带 boot 自愈/取证逻辑（cache 双槽心跳、`v168-klog`、`BOOT_OK_DEADLINE`、`AUTO_REBOOT`）；
- 改完必须 `sh -n init`；会触发**每次启动**的 rootfs 供给，写错会回 Android（`AUTO_REBOOT`）。

## packages/ —— 包清单与包集

见 [`packages/README.md`](packages/README.md)。三套包集（NetworkManager、BlueZ、
wpa_supplicant）就是出机 rootfs 里实际用的包，版本与安装方式都在该文件里说明。

## 从零复现 rootfs（顺序）

1. **基础系统**：Debian 13 trixie arm64 minbase + systemd（`debootstrap`；主工程 `tools/mkdebian.sh`）。
2. **apt 包**：按 `packages/apt-manual-install.txt` 安装（含 `weston`、`seatd`、`libinput`、
   `alsa-utils`/`alsa-ucm-conf`、`gpsd`/`geoclue`、`adbd` 34.0.5、`fake-hwclock`、
   `systemd-timesyncd`、`iio-sensor-proxy`、调试工具等）。
3. **三套包集**：NetworkManager（`nmdeb.tgz` → `nm-install.sh`）、BlueZ（`bluedeb.tgz`）、
   wpa_supplicant；命令见 `packages/README.md`。
4. **覆盖层**：按上表把 `userspace/` 拷到 rootfs 对应位置；编译 5 个 C 小工具；
   安装 UCM2 配置；按需改 `example-ssid*.nmconnection` 并设 0600。
5. **模块**：用 `v168-7.0.10` 分支构建的内核模块（`wmt_drv`/`mtk_stp_*`/`goodix_ts`/
   `mt6328_battery`/`ncp1854_charger`/`gnss-mtk-connsys`/`mtk-kpd-mt6735` 等）放进
   `/lib/modules/7.0.10/`（或用 init 的 `/mnt/data/local/tmp/*.ko` 刷入机制）。
6. **固件**：从自己的原厂 Android 备份把 `/system/etc/firmware/` 的 WMT 固件和
   `nvram` 拷到 `/etc/firmware`（与 `/etc/firmware/WMT_SOC.cfg` 配套）。
7. **GNSS**：按 `gnss/README.md` 组装 `/opt/armhf`（armhf glibc 运行时 + 自编译
   `libsoftfpmath/libbionicthr/libbionicshim/mnld-lite-proxy/v168-nmea-fanout` +
   从手机取出的 `libmnl.so`），装 `90-v168-gnss.rules`，拷 `v168-gnssd*` 到 `/opt/armhf`，
   首次提取 NVRAM 种子；`sh /opt/armhf/v168-gnssd-setup.sh` 接入 gpsd/GeoClue。
8. **initramfs**：`initramfs/init` + `initramfs/opt/` 打进 `initramfs.cpio.gz`（busybox applet
   软链在构建时创建，见 `initramfs/README.md`）。
9. **打包**：ext4 镜像放到设备 `/data/local/tmp/v168-rootfs.img`；用 `v168-7.0.10` 内核
   按 `docs/7` 打 `boot.img`（`zimage64 shim` 路线），`fastboot boot boot.img`。

## 开机验收（rootfs 起来后）

```sh
systemctl --failed                       # 应为空
systemctl is-active v168-wmt v168-wmt-launcher v168-bt v168-battguard \
    v168-keyd v168-session-guard v168-usb-manager v168-console v168-klog v168-weston
nmcli device status                      # mt6625_0 由 NetworkManager 管理（若已配置）
hciconfig | head -3                      # hci0 UP RUNNING
ls /sys/class/leds | head; cat /proc/asound/cards
cat /proc/cmdline                        # 应为 DTB 的 zimage64,cmdline-override 字符串
```

各子系统的详细验收/排障步骤见主工程 `docs/` 的专题文档（23 音频、28 GNSS、30 USB、
34 adb、37 显示合成器、38 电源……）。

## 已知限制 / 未纳入

- **摄像 WIP（未提交）**：`v168-preview` 及其源码、camera-flash、`imx219`/`mtk-seninf`/
  `clk-v168-sensor-mclk`、摄像 DTS 节点、摄像相关模块加载配置等——等摄像定型后单独补交。
- **闭源固件/镜像不入库**：WMT/WiFi/BT/GNSS 固件、`v168-rootfs.img`、adbd 二进制等；
  见 `packages/README.md`。
- **出机 rootfs 中部分单元/脚本比 `userspace/` 归档新**（后续轮次的小修）：例如
  `v168-adb2` 用的是 `initramfs/opt/` 里的 v3 + `start_console()`；`v168-usb-manager`、
  `v168-devsnap` 等以 `initramfs/opt/` 为最新；`userspace/` 里保留的是对应的源码/脚本与
  历史版本，便于对照。
- **个人数据已清洗**：WiFi SSID/PSK 已替换为 `example-ssid*` / `<WIFI_PSK>`；主机侧带
  Windows 路径的调试脚本（`boot-img.sh`、`boot-k*.sh`、`sdcard-sd-hotplug-verify.sh`）、
  `launcher.dis` 与二进制产物未纳入。
