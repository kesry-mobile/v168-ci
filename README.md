# v168-ci

V168 移植项目的主仓库：只负责「文档 + 流程 + 自动化」，不存放内核与 edk2 源码（分别在 [kernel](https://github.com/kesry-mobile/kernel)、[edk2](https://github.com/kesry-mobile/edk2) 仓库）。

设备：V168（MediaTek MT6737T，4×Cortex-A53，**64 位 SoC**；原厂 Android 6 为 32 位用户态 / 32 位内核 / 2 GB + 16 GB），原机内核 MTK 3.18.19（gcc 4.8，2017-09-11）；本项目主线内核按 **arm64** 构建。

## 职责

| 范围 | 内容 |
| --- | --- |
| 移植文档 | 设备信息、分区备份说明、阶段计划、移植笔记（`docs/`） |
| 脚本工具 | 经过验证的 boot 打包/解包、dtb 反编译等脚本（`tools/`） |
| 解包产物 | 从原机镜像提取/反编译的中间产物（`artifacts/`） |
| 工作流 | 构建、打包、刷机、回滚的操作步骤（`workflows/`） |
| CI/CD | GitHub Actions：内核与镜像构建、产物归档、Release |

## 目录规划

```
docs/            移植文档；0-progress.md 是进度与文档索引的入口
tools/           经过验证、可复用的脚本
artifacts/       原机镜像的解包产物（boot.img → header/dtb/dts/ramdisk 清单）
initfs/          rescue initramfs 的源码与构建脚本（CI 里构建 initramfs.cpio.gz）
wmt/             WMT/WiFi 用户态 wmtctl（Go，替代原厂 bionic wmt_loader/6620_launcher）
zimage64/        zimage64 shim（GPL-2.0，上游 + 我们改的 main.c）：不改 LK 的 64 位引导
rootfs/          用户态集成包：initramfs 的 init（rescue 用）+ debian13/（Debian 13 rootfs 构建：
                 build-rootfs.sh 从官方 Debian 13 arm64 云镜像 disk.raw 拷出根文件系统、chroot 里
                 apt 装 packages.list、装模块/WMT 固件(/etc/firmware)/wmtctl/overlay、打 ext4 +
                 Android sparse 镜像）
rocknix/         ROCKNIX（复古游戏系统）移植版出包：build-rootfs.sh（官方 H700 发布包的 SYSTEM + V168 的
                 模块 / 固件 / 设备配置 + 定制 Switch UI 的 EmulationStation + New-Switch2 主题 → squashfs → ext4 → sparse）、
                 extract_initramfs.py、check_kernel_config.py、prebuilt/emulationstation（es-custom 分支编译的定制 ES）、
                 overlay/（V168 设备 quirk 与 systemd 服务）
workflows/       可执行的操作流程（刷机、构建、回滚）
.github/         CI 工作流：`build.yml`（7.0.10 内核：内核 + zimage64 shim + initramfs + boot.img + Debian 13 rootfs，
                  artifact `v168-build` / `v168-modules` / `v168-rootfs`）、`build-7.3.9.yml`（7.3.9 内核，
                  同一套步骤，artifact 名字带 `-7.3.9`）、`rocknix.yml`（内核分支 `v168-rocknix-7.0.10` +
                  官方 ROCKNIX 用户态 → `boot-rocknix-v168.img` + `v168-rocknix-rootfs.simg`）、`edk2.yml`（UEFI）、
                  `release.yml`（正式发版：三条线按 `YYYYMMDD-N` 发布统一命名的 boot/rootfs）。
                  不再出 LK 产物；原厂 LK 不改，
                  `lk/patch_stock_lk.py` 留在仓库里备用
```

> 内核出包有两条线，各一个工作流文件：`build.yml`（内核分支默认 `v168-7.0.10`，2026-12-19 由 kernel.yml /
> shim.yml / lk.yml / lk-patch.yml / bootimg-check.yml 合并而来）和 `build-7.3.9.yml`（内核分支默认 `v168-7.3.9`，
> 2026-12-24 新增）。dispatch 输入相同：`kernel_branch`、`defconfig`（默认 `v168_defconfig`）、
> `initramfs`（`prod` 默认 / `rescue`）、`use_proxy`、`upload_release`。
> 两条线的 **ccache 单独一份**（`build-7.3.9.yml` 用固定标签 `v168-7.3.9`，两边都不回退到对方的缓存）。
> 两个工作流的步骤内容是重复的，改出包逻辑时两边一起改。ROCKNIX 线（`rocknix.yml`，内核分支 `v168-rocknix-7.0.10`）
> 是第三个工作流，只复用同一套 boot.img 打包方式，不出 Debian rootfs。

`docs/`、`tools/`、`artifacts/`、`initfs/`、`.github/` 已建立（各带一份说明文件），`workflows/` 在对应内容落地时创建。

### CI 产物（2026-12-20 起）

`build.yml`（7.0.10）两个 job（`rootfs` 依赖 `build`）：

| job | artifact | 内容 |
| --- | --- | --- |
| `build` | `v168-build` | `rescue-boot-v168.img`（带 initramfs、不挂分区）、`boot-linux-v168.img`（无 initramfs，`root=PARTLABEL=linux`）、`Image`、`v168.dtb`/`v168-linux.dtb`、`kernel*.shim`、`initramfs.cpio.gz`、`build-info.txt`、`SHA256SUMS` |
| `build` | `v168-modules` | `out/modtree/lib/modules/**/*.ko*` + `modules.*`（247 个 `.ko.zst`，给 rootfs job 复用，不自己编内核） |
| `rootfs` | `v168-rootfs` | `v168-debian13-rootfs.simg`（Android sparse，**线刷用**）、`v168-debian13-rootfs.img.gz`、`rootfs-info.txt`、`SHA256SUMS` |

`build-7.3.9.yml`（7.3.9，2026-12-24 起）同样两个 job，artifact 名字都带 `-7.3.9`，两张镜像的文件名也带。**实机状态**：7.3.9 已实机启动 Debian 13 且 Wi-Fi 正常（修复见 [12-kernel-7.3.9-rebuild.md](docs/12-kernel-7.3.9-rebuild.md)），reboot 慢关机修复在 kernel `955ee4720`：

| job | artifact | 内容 |
| --- | --- | --- |
| `build` | `v168-build-7.3.9` | `rescue-boot-v168-7.3.9.img`、`boot-linux-v168-7.3.9.img`、`Image`、`v168.dtb` / `v168-linux.dtb`、`kernel*.shim`、`initramfs.cpio.gz`（模块在 `/lib/modules/7.3.9/`）、`build-info.txt`、`SHA256SUMS` |
| `build` | `v168-modules-7.3.9` | 7.3.9 的完整模块树（给 rootfs job 复用） |
| `rootfs` | `v168-rootfs-7.3.9` | Debian 13 rootfs（模块 7.3.9）：`v168-debian13-rootfs.simg`、`.img.gz`、`rootfs-info.txt`、`SHA256SUMS` |

- rootfs 基础 chroot 用 `actions/cache` 缓存，key = `hashFiles('rootfs/debian13/packages.list')`；
- 原厂 LK 的 fastboot sparse 只认 RAW+DONT_CARE → **必须刷 `.simg`**（raw 镜像会被 fastboot 重编码出 FILL → `Unknown chunk type`）；
- rootfs 里 WMT/WLAN 是两个服务：`v168-wmt.service` = `v168-wmt-up.sh`（modprobe WMT 模块 → `wmtctl loader` → `modprobe wlan_gen2` → `exec wmtctl launcher -p /etc/firmware`）；**`v168-wifi.service`** = `v168-wifi-up.sh`（等 `/dev/wmtWifi` → **`wmtctl wifi on`**（写 `/dev/wmtWifi` `'1'` → `wmt_func_on(WIFI)` → `wlanProbe` → `wlan0`）→ 等 `/sys/class/net/wlan0`）；这一步缺了 wlan0 永远不会出现（2026-12-21 定位）；
- rootfs 基础 chroot 的 qemu+binfmt 注册放在 `SKIP_BASE` 判断**之前**（缓存命中时也要注册，否则 `chroot` 报 `Exec format error`）；
- 本地解包的 artifact **只用于临时验证**（刷机 / 校验 / debugfs 检查），验完即删，不留在工作区也不另存目录。

### ROCKNIX（2026-12-24 起）

`rocknix.yml` 给群友出「能在 V168 上玩复古游戏」的 ROCKNIX 镜像，和 Debian 线相互独立。两个 job（`rocknix` 依赖 `kernel`）：

| job | artifact | 内容 |
| --- | --- | --- |
| `kernel` | `v168-rocknix-kernel` | 内核分支 `v168-rocknix-7.0.10`（以 `v168-7.0.10` 为基准，`v168_defconfig` 补了 ROCKNIX 需要的选项；ccache 单独一份）：`Image`、`v168.dtb`、`modules.tgz`（未压缩的 `.ko`）、`wmtctl`、`mkzimage64`、`kernel.config`；编完先过 `rocknix/check_kernel_config.py` |
| `rocknix` | `v168-rocknix` | `boot-rocknix-v168.img`（shim + 内核 + ROCKNIX 的 initramfs + DTB）、`v168-rocknix-rootfs.simg`（刷 linux 分区：官方 H700 发布包的 SYSTEM 换上 V168 的模块 / 固件 / 设备配置）、`initramfs.cpio.gz`、`rocknix-info.txt`、`SHA256SUMS` |

- 刷法：`fastboot flash linux v168-rocknix-rootfs.simg`（会盖掉 linux 分区上的 Debian）+ `fastboot flash boot boot-rocknix-v168.img`；
- 用户态不从头编：ROCKNIX 的构建系统要编几千个包，官方 H700 镜像和本机同为 4×A53，只换与设备有关的部分；
- 在线更新、`installtointernal`、`fs-resize` 在 V168 版里被停用（会覆盖掉 V168 的模块 / 配置，或重写手机分区表）；
- 界面默认简体中文（EmulationStation 的 zh_CN 翻译 + RetroArch 中文菜单，字体用镜像自带的 Noto Sans CJK SC），默认主题为仓库 `themes/New-Switch2/` 下的定制 Switch HOS 主题；
- Port 游戏：ROCKNIX 自带 PortMaster 和 box64 / box86 转译层，端口游戏本身要在 PortMaster 界面里联网下载；内核为此把 `FUSE_FS` 改成内置；
- 社区主题：按 Batocera 主题列表的 GitHub 星数内置 5 个（`rocknix/themes.list`，固定提交 + sha256），可在设置里切换；默认用定制 New-Switch2 主题（深浅双 HOS 配色、矢量底栏图标、原创合集头像）；
- Switch 风格 UI（2026-12-30–2027-01-01，第 148–154 条，真机热挂载逐项验收，定制 ES 经 `es-custom` 分支编译后放入 `rocknix/prebuilt/emulationstation`）：大封面圆角软件首页（最近游玩优先、全局去重、平滑横滑）、5×2 封面网格列表、宽松 Noto CJK 全屏菜单、Switch HOS 深浅双配色与像素对齐、底部 6 圆彩色线稿图标与掌机轮廓、充电呼吸与几何直绘电池、滑条整轨触屏拖动、单「合集账号」头像切换合集与封面槽位懒加载复用、右上角翻页与切换合集搜索、所有游戏排除工具/Splore；最新 ES sha256 `a804df213287…`（10,625,072 B，`main` `035f1e5` 出包）。详见 [docs/13-rocknix.md](docs/13-rocknix.md) 第 11.16–11.22 节；
- USB：2026-12-29 起改为 OTG 角色管理（不再提供 RNDIS 网络和 CDC-ACM 串口）——默认 device；插入 OTG 适配器由内核 `usb-conn-gpio` 的 ID 中断自动切 host 并输出 5V、拔出回 device；设置里新增「USB OTG 模式」手动开关（仅手动开启时弹 Switch 风格确认框告知输出 5V，自动识别不弹窗），手动模式下拔出 USB 设备或 OTG 适配器自动回 device/auto；auto 模式另有每秒核对 `id_level` 与实际角色的自纠（连续 3 秒不一致自动改回，防充电时卡在 host），内核 `usb-conn-gpio`/`mediatek` 角色幂等也核对硬件 `HM` 状态。手柄默认 `InvertButtons=false`（A 确认、B 返回）并补齐左摇杆导航映射。OTG 设置页为两行单开关（开关状态与图标一致、手动开不偷关、手动关立即回自动、开启时弹 5V 确认）。详见 [docs/13-rocknix.md](docs/13-rocknix.md) 第 11.11、11.14、11.15 节；
- OTG 供电与 USB 手柄（2027-01-01，内核 `v168-rocknix-7.0.10` `101e4319c` + `6e22c585c`，待真机验证）：**NCP1854 在主机模式下会把自己升压的 5V 当成充电器**（`CHRDET` 看到自家 VBUS → `charger plugged in` / `port dcp`），下游设备拔掉后芯片 latch 到 `otg fault`，旧逻辑连修 8 次把 `OTG_EN` 清掉、端口丢 5V 且不恢复（regulator 仍以为开着），之后新插的设备只打印 `new full-speed USB device number N` 就停住——这就是「OTG 鼠标能用、换手柄无效」的直接原因；现在 `otg_active` 期间不把 VBUS 当充电器、故障时只重新武装升压。另外本机 USB 手柄（ShanWan Q34，`045e:028e`）枚举、控制端点都正常，但中断 IN 一直 NAK、一个输入报告都不发（鼠标同一通路正常）：打开 `CONFIG_JOYSTICK_XPAD_FF`/`_LEDS` 并在 `xpad_start_input()` 里对 Xbox360 补发 Windows XUSB 式启动包（LED 常亮 `01 03 06` + 震动 off `00 08 00*5`）。详见 [docs/13-rocknix.md](docs/13-rocknix.md) 第 11.23 节；
- 触摸：本机没有游戏按键。界面靠触摸（sway、EmulationStation 都把触摸当鼠标），RetroArch 游戏里用屏幕上的虚拟手柄（`usr/share/retroarch-overlays/gamepads/gba_easy_touch/v168-touch.cfg`，边框装饰因此默认关闭），RetroArch 菜单换成可触摸的 materialui；
- 咪咕手柄：咪咕 CM GamePad 走私有 RFCOMM 协议（不是 HID），镜像内置用户态中间层（`usr/lib/v168-migupad/`，纯 Python3 标准库，`v168-migupad.service`）。绑定的是**蓝牙设备 MAC 列表**（`/storage/.config/v168-migupad.json` 的 `bindings`，可绑多只、无 1P/2P 槽位）；在「设置 → 手柄与传感器 → 咪咕手柄」页内搜索/点选即自动 PIN `0000` 配对并连接（不要用普通蓝牙设置连，咪咕不是 HID 连不上属正常），已绑定项可进详情页重新连接或移除绑定。未绑定零动作、不影响其它蓝牙手柄。玩家号位（1P/2P）由**实际连接先后**决定：虚拟手柄在咪咕连上那一刻才创建、断开即销毁，与普通手柄按同一时间线排序，断开重连重新排位；回连与普通蓝牙手柄一样可唤醒软休眠屏幕。详见 [docs/13-rocknix.md](docs/13-rocknix.md) 第 11.12 节；另内置 Switch 风格「手柄检测」页（系统设置入口，实时点亮按键/摇杆/扳机，多手柄自动切换），见第 11.13 节；
- 原理、布局、改动清单和待验证项见 [docs/13-rocknix.md](docs/13-rocknix.md)。**已在真机跑通**（主界面 GPU 显示、游戏/声音/手柄/Wi-Fi/蓝牙均已验证，见 docs/13 第 11 节）。

### 发版（release，2026-12-28 起）

正式发版由 `.github/workflows/release.yml` 统一完成，文档见 [docs/14-release.md](docs/14-release.md)。

- **版本号**：`YYYYMMDD-N`（北京时间当天第 N 次发版，如 `20261228-1`）。推同名 tag 触发；也可以手动
  `Run workflow`（版本号留空自动取下一个序号）。
- **发布内容**：Debian 13 + 7.0.10、Debian 13 + 7.3.9、ROCKNIX + 7.0.10 三条线；**EDK2 暂不入发版**
  （UEFI 仍由 `edk2.yml` 的 `v168-uefi-release` 单独提供）。
- **命名**：
  - `boot-<系统>-<内核版本号>.img`（`boot-debian13-7.0.10.img` / `boot-debian13-7.3.9.img` / `boot-rocknix-7.0.10.img`）
  - `rootfs-<系统>-<内核版本号>.simg`（fastboot 线刷）和 `rootfs-<系统>-<内核版本号>.img`（raw / dd）
  - `rescue-boot-v168.img` / `rescue-boot-v168-7.3.9.img`：不套上面的命名，**单独保留**
- **来源**：默认取 `build.yml` / `build-7.3.9.yml` / `rocknix.yml` 在 `main` 上最近一次成功的 run；
  dispatch 可传 run id 固定来源。工作流会核对内核分支 / rootfs 模块版本，不匹配就失败。
- **2 GiB 限制**（2026-12-28 用户确认**可以分卷**）：ROCKNIX rootfs（simg ≈ 2.10 GiB、raw img ≈ 2.39 GiB）超过 GitHub Release 单附件
  2 GiB 上限，自动按 1900 MiB 分卷为 `.part01` / `.part02`，下载后 `cat <原名>.part* > <原名>` 合并；
  其余资产按原名上传。`SHA256SUMS` 覆盖全部附件（含分卷），`release-info.txt` 记录来源 run / 内核提交。
  **只有 release 工作流分卷**；`build.yml` / `build-7.3.9.yml` / `rocknix.yml` 的 artifact 保持完整、不拆卷。
- **试跑**：dispatch 勾 `dry_run` 只整理资产并上传 `release-summary` artifact（`release-info.txt` / `SHA256SUMS` / `release-notes.md`），不创建 Release。**2026-12-28 已正式发布 `20261228-1`**（release run `52214729952`，tag 指向 `2d306f7`，15 个附件全部 uploaded）；此前 dry_run 为 run `52211870018`（来源 run `51798924400` / `51602897968` / `52121198057`）。
- 整理逻辑在 `tools/release-assets.sh`（`prepare` / `finalize` / `notes`），命名映射与校验见 `docs/14-release.md`。

## 文档约定

- `docs/` 下按 `N-主题.md` 命名，编号连续、定下后不改名；`0-progress.md` 固定为进度总览，每次有实质进展都要更新它。
- 每个专题文档写清：结论、证据（本机镜像 / 源码 / 社区链接 / 实测）、风险与待验证项。
- 当前文档：[0-progress.md](docs/0-progress.md)（进度索引）、[1-lk-boot-64bit.md](docs/1-lk-boot-64bit.md)（LK 引导 64 位内核探查与实机结论）、[2-bootimg-analysis.md](docs/2-bootimg-analysis.md)（原机 boot.img 拆包分析）、[3-64bit-chain.md](docs/3-64bit-chain.md)（64 位启动链）、[4-watchdog.md](docs/4-watchdog.md)（看门狗）、[5-wmt-port.md](docs/5-wmt-port.md)（WMT/WiFi/BT/GPS 移植与 Go 用户态）、[6-modem-port.md](docs/6-modem-port.md)（modem 移植，暂停）、[7-不改LK启动Linux移植指南.md](docs/7-不改LK启动Linux移植指南.md)（第三方 zimage64 shim 方案）、[8-rootfs-7.0.10.md](docs/8-rootfs-7.0.10.md)（7.0.10 rootfs 集成包）、[9-edk2-mt6735-community-research.md](docs/9-edk2-mt6735-community-research.md)（EDK2：MT6735 / MT6737 社区移植调研与路线）。
- 2026-12-23 起追加：[10-edk2-port.md](docs/10-edk2-port.md)（EDK2 移植设计）、[11-uefi-install.md](docs/11-uefi-install.md)（安装 UEFI 并引导 Debian 13）。
- 2026-12-24 追加：[12-kernel-7.3.9-rebuild.md](docs/12-kernel-7.3.9-rebuild.md)（内核换代：按 v168-7.0.10 相对上游的差异重建 v168-7.3.9——差异基准、重建步骤、7.0.10 → 7.3.9 的冲突与接口适配清单、`build-7.3.9.yml`）。
- 2026-12-24 追加：[13-rocknix.md](docs/13-rocknix.md)（ROCKNIX 移植：启动链、分区布局、内核分支 `v168-rocknix-7.0.10`、对官方 SYSTEM 的改动、刷机、已知限制）。
- 2026-12-28 追加：[14-release.md](docs/14-release.md)（发版：`release.yml`、版本号 `YYYYMMDD-N`、boot/rootfs 命名、rescue boot 单独保留、edk2 暂不入发版、2 GiB 分卷）。

## 工具约定

- `tools/` 只收验证通过的脚本；试验脚本放工作区 `temp/`，验证后再迁入。
- 现有脚本：`bootimg.py`（boot.img 解包/打包/信息，已用回环打包验证字节一致）、`dtb2dts.py`（dtb → dts 反编译）、`fastboot-mode/`（`v168_fastboot.ko` 源码：主线 Linux 里置 PMIC `RTC_PDN1` bit13，下次复位原厂 LK 直进 fastboot）。用法见 `tools/README.md` 与 `tools/fastboot-mode/README.md`。`rocknix/` 下的脚本（只在 CI 里跑）见 `rocknix/README.md`。
- 脚本带 `--help`、参数化输入输出、不硬编码路径与凭据；破坏性操作必须显式开关。

## 约定

- 不提交：内核源码、edk2 源码、凭据（token/密钥）、大体积临时文件。
- 原机分区备份是工作区物料，默认不入库；确需归档时单独评审（工作区根目录整体规划文档的待确认事项里记有 Git LFS 方案）。
- 脚本里禁止硬编码 token，凭据只从本地 `security/github_token` 读取。
- **禁止一切本地编译工作**：内核、LK、initfs 等构建只在 CI/远端进行；本地只做文档、脚本、镜像打包与设备侧操作，也不在本地跑 qemu。
- 提交信息：`<area>: <summary>`，例如 `docs: 添加分区表说明`、`ci: 内核构建工作流`。

## 本地凭据

克隆本仓库后执行一次，之后 push 免密（只影响本仓库）：

```bash
git config --local credential.helper store
```

token 放在工作区的 `security/github_token`，不要写进任何被提交的文件。
- [x] 双 boot 出包（2026-12-20）：`rescue-boot-v168.img` 13,381,632 B `1cc2b500…e726`（initramfs 不挂分区/不 switch_root）；`boot-linux-v168.img` 7,268,352 B `7c1af1e7…fa72`（无 initramfs，`root=PARTLABEL=linux rootfstype=ext4 rootwait rw`）；Image 23.5→17.2 MB；initramfs 加静态 `mkfs.ext4`
- [x] 一个工作流两个并行 job 全绿（2026-12-20，run 50601307509 / `dd5ed20`）：`v168-build`（rescue-boot-v168.img 13,381,632 B `b88642eb…`、boot-linux-v168.img 7,268,352 B `596babdd…`）+ `v168-rootfs`（v168-debian13-rootfs.simg 226,391,424 B `db1ef92d…`、v168-debian13-rootfs.img.gz 94,188,890 B `e90d55b7…`）
