# 9 · MT6735 EDK2 社区移植调研

- 日期：2026-12-23
- 目的：启动 P2（EDK2 引导）前，查清社区对 MT6735 / MT6737 的 EDK2（UEFI）移植做到了哪一步，哪些代码可以复用，距离「完整可用」还差什么
- 结论口径：本文所有「已验证」都指**来源仓库自己的实机证据**；V168 上没有任何一项经过验证。标「推断」的是根据源码结构做的判断，动手前要逐项核对

## 1. 结论

1. **MT6735 / MT6737 没有完整可用的 EDK2。** 社区里唯一的 MT6735 代码在 [Project-Silicium/Mu-Silicium](https://github.com/Project-Silicium/Mu-Silicium)（`Silicon/MediaTek/MT6735Pkg` + `Platforms/Lenovo/a850lcPkg`），2026-11-17 合并，只做到 UEFI 界面这一层：显示、按键、MT6328 电源键、复位。**没有存储驱动、没有 USB、没有 ACPI**，不能启动任何系统。
2. **MT6737（M / T）没有任何 EDK2 项目。** GitHub 仓库、代码、issue / PR 搜索和 GitLab、Gitee 搜索结果都是零。
3. **MT6735 主线社区（GitLab `mt6735-mainline`）走的是 U-Boot + bootshim 路线，不做 EDK2。** 它的 U-Boot 有 MT6735 的 MMC、MT6328 PMIC / RTC / 稳压器、电源域、MUSB、DRAM 驱动，是写 EDK2 驱动时最好的寄存器级参考，但 2023-02 之后没有更新。
4. **上游没有 MediaTek。** `tianocore/edk2-platforms` 的 `Silicon/` 下没有 MediaTek，`edk2-porting` 组织也没有 MediaTek 仓库。
5. **「完整可用」的样板是同一作者的 [kesry/edk2-mt6771](https://github.com/kesry/edk2-mt6771)**（OPPO A3，MT6771）：rEFInd 引导 Linux、microSD 读写、eMMC 读、USB 键盘、实体按键、显示都在真机上工作。它的打包、CI、文档结构可以直接沿用，但 SoC 驱动搬不过来（MT6771 的 USB 是 xHCI，MT6735 是 MUSB；它的 eMMC 驱动是只读的 GPL 移植）。
6. **V168 的入口和社区方案不同。** 社区的 MT6735 / MT8735 / MT6739 / MT6771 移植全部依赖原厂 LK 的 K64 路径（boot image 的 cmdline 第三段写成 `64`，由 LK 自己发 `smc 0x82000200` 再跳到内核入口）。V168 的原厂 LK 实测永远按 32 位协议跳 `kernel_addr`，所以 V168 必须走本项目已经验证过的 32 位 shim 路线（shim 自己发 `smc 0x82000200`），这一点没有现成的 EDK2 代码，但 shim 本身只有几十行。

## 2. 调研方法与覆盖范围

| 渠道 | 方式 | 结果 |
| --- | --- | --- |
| GitHub | REST API：仓库搜索（`edk2 mt6735`、`edk2 mt6737`、`uefi mt6735/6737`、`edk2 mediatek`、`mt6737m`、`mt6737t`、`bootshim` 等 20 余组关键词）、代码搜索（`mt6735 extension:dsc`、`mt6737 extension:dsc`、`mt6739 extension:dsc`、`mt6735 edk2` 等）、issue / PR 搜索、逐个仓库读目录树、提交历史和 PR 讨论 | 见第 3 节 |
| GitLab | 公开 API 按关键词搜项目，列出 `mt6735-mainline` 组的全部项目 | 只有 `edk2-mtk` 的旧副本和 U-Boot / bootshim / 内核 |
| Gitee | 公开搜索 API | 零结果 |
| 本工作区 | `README.md`、`v168-ci/docs/`、`v168-ci/zimage64/`、`kernel/arch/arm64/boot/dts/mediatek/` | V168 的入口约束与硬件事实（第 4 节） |

没有覆盖到的：XDA、4PDA 等论坛（本机网络下搜索引擎超时或结果被过滤，论坛需要登录）。这两个地方历史上有多款联发科机型的 UEFI 移植，本文的「零结果」只代表公开代码托管平台。

## 3. 逐项结果

### 3.1 与 MT6735 / MT6737 直接相关

| 项目 | 对象 | 活跃度 | 做到了什么 | 缺什么 |
| --- | --- | --- | --- | --- |
| [Project-Silicium/Mu-Silicium](https://github.com/Project-Silicium/Mu-Silicium) 的 `MT6735Pkg` + `a850lcPkg` | Lenovo TAB 2 A8-50LC（PR 里写 MT8735，即 MT6735 的平板型号；`a850lc.dsc` 里 `SOC_TYPE` 0 = MT6735、1 = MT8735） | PR [#2190](https://github.com/Project-Silicium/Mu-Silicium/pull/2190)，作者 NORTCHOT，2026-11-17 合并，+3137 行 / 35 个文件，之后没有改动 | SEC：关看门狗、启动 CPUXGPT、把 OVL 第 0 层设成不透明；DXE：`SimpleFbDxe`（借 LK 的帧缓冲，800×1280）、`KeypadDxe`、`PmicWrapperDxe`、`MT6328PmicDxe`、`ResetSystemRuntimeDxe`（TOPRGU）、RTC、`VariableRuntimeDxe`、`BdsDxe`；PR 附图证明到了 BDS 界面 | `MT6735Pkg` 只有 GPIO / pwrap / 复位 / SEC 四个库，没有 `MsdcImplLib`、`ClockImplLib`，所以 `MsdcDxe` 走空实现——**没有 eMMC / SD 卡**；没有 USB；ACPI 表被注释掉；`MT6328PmicDxe` 只读电源键 / Home 键状态，稳压器函数全部返回 `EFI_UNSUPPORTED`；`PLATFORM_VERSION 0.1` |
| [WolfLink115/edk2-mt6739](https://github.com/WolfLink115/edk2-mt6739) | MT6739（同代 Cortex-A53，2018 年），机型 TCL Flip2（`tflip6`） | 只有一天提交（2024-12-03），★2 | Renegade 风格（SimpleInit），`SimpleFbDxe` + 按键，boot image v2，`bootopt=64S3,32S1,32S1` | 没有存储、没有 USB；与 MT6735 不同 SoC，只有结构上的参考价值 |
| [mt6735-mainline/bootshim](https://gitlab.com/mt6735-mainline/bootshim)（MIT） | MT6735 / MT6737T 上「LK 不切 64 位」的机型，README 点名 Samsung Galaxy Grand Prime+ | 2022-09 起未更新 | 3 条 AArch32 指令：`r0 = 0x82000200`、`r1 = AArch64 入口`、`smc #0`；后面直接拼接任意 AArch64 裸机程序 | 不涉及驱动；和本项目的 `zimage64` 是同一个机制 |
| [mt6735-mainline/u-boot](https://gitlab.com/mt6735-mainline/u-boot) | MT6735（含 Galaxy Grand Prime+ 的 `grandpplte` defconfig） | 2023-01-31 至 2023-02-20 集中提交，之后停更 | MT6735 的 DRAM 控制器、**MMC**、**MUSB**、PWM、电源域、**MT6328 PMIC / 稳压器 / RTC / 电源键**驱动（AArch32） | 是 U-Boot，不是 EDK2；32 位 U-Boot 不能直接链式加载 AArch64 的 EDK2 |

### 3.2 同厂商、可借鉴的 EDK2 项目

| 项目 | SoC / 机型 | 活跃度 | 可借鉴的部分 | 对 V168 不适用的部分 |
| --- | --- | --- | --- | --- |
| Mu-Silicium 的 MediaTek 公共部分（`Silicon/MediaTek/MediaTekPkg` 与 `MT6768Pkg`、`MT6789Pkg`） | MT6768、MT6789 | 随 Mu-Silicium 持续维护（最近一次推送 2026-12-22） | 公共驱动：`ClockDxe`、`GpioDxe`、`PmicWrapperDxe`、`MT6328PmicDxe`、`MT6358PmicDxe`、`MsdcDxe`；平台库：内存映射、启动管理器、变量存储、SimpleFb、按键 | MT6735 没有 `ClockImplLib`、`MsdcImplLib`，要自己补 |
| [kesry/edk2-mt6771](https://github.com/kesry/edk2-mt6771)（BSD-2-Clause，`Mt6771MmcHostDxe` 为 GPL-2.0） | MT6771 / OPPO A3 | 2026-11-26 创建，2026-12-18 最后提交 | 「完整可用」的样板：`LK → boot.img（BootShim）→ EDK2 → rEFInd → 内核`；BootShim 的 arm64 Image 头曾被 LK 拒收，修法有记录；CI 五个 job（固件、ESP、Wi-Fi 用户态、内核、rootfs）；文档按主题拆分；eMMC 写保护区的教训 | 驱动全部是 MT6771 的：eMMC 只读（写入是桩）、USB 是 xHCI（MT6735 是 MUSB）、PMIC 是 MT6358；基底 `edk2-mtk` 的 `MT8183Pkg` 是替身 |
| [linux-mediatek/edk2-mtk](https://github.com/linux-mediatek/edk2-mtk)（BSD-2-Clause） | MT6765（Nokia 3.1 Plus、FPlus T1100）、MT6789（Redmi Note 13 Pro 4G）、MT8183（Mashtab T1） | 2023-12 创建，`next` 分支最后提交 2025-08-26，★40 / 30 fork | 经典 edk2 构建（`build.sh`）、PrePi 结构、`SimpleFbDxe`、`KeypadDxe`、`RamDiskDxe`、MT6357 / MT6358 PMIC 与 RTC 库、串口库；`kesry/edk2-mt6771` 以它为基底 | 没有 MT6735；`next` 分支没有 MSDC 驱动（另有 `next-msdc` 分支，没有并入）；一年多没有维护 |
| [officialmelon/Mu-Barley](https://github.com/officialmelon/Mu-Barley) | MT6768 / Lenovo TB330XU | 2026-08-22 至 2026-09-27 | 在 Mu-Silicium 上给 MSDC 驱动补了 eMMC / microSD 的块设备枚举、位宽协商和文件系统栈（后期的提交记录显示卡在 SD 端口响应顺序等问题上，是否完全可用未知）；把 UEFI 日志写进 ramoops 区域、重启后从 Linux 读取的调试办法；`MtkMusbHostDxe` 的目录和寄存器头文件 | 它的 MUSB 主机驱动只是**编译桩**（文件头写明「不注册、不写硬件」），不能当作已有实现；SoC 是 MT6768 |
| maozi-114/Mu-Mediatek、gustavorb1214/edk2-mtk-1 | MT6765 | 小规模个人移植 | 同上的子集 | 同上 |
| WP4Android/edk2-mediatek、WP4Android/bootloader-uefi-mt6739、jsbsbxjxh66/mtk-edk2-porting | — | 2021 / 2026 建立后没有内容 | 无 | 只有 README 或空仓库 |

### 3.3 搜索为零的组合

仓库搜索 `edk2 mt6735`、`edk2 mt6737`、`uefi mt6735`、`uefi mt6737`：零；代码搜索 `mt6737 extension:dsc`：零；`mt6735 extension:dsc` 只命中 Mu-Silicium 及其 3 个副本；issue / PR 里带 `mt6737` 且带 `edk2` 的：零；带 `mt6735` 且带 `edk2` 的，相关的只有 Mu-Silicium #2190。

## 4. V168 与社区方案的差异

| 项 | 社区 MT6735 / MT6771 / MT6739 的做法 | V168 的实测事实（来自 `README.md`、`docs/3-64bit-chain.md`、`docs/7-不改LK启动Linux移植指南.md`、`v168-ci/zimage64/`） | 影响 |
| --- | --- | --- | --- |
| 进入 64 位的方式 | 依赖原厂 LK 的 K64 路径：boot image 头写 `kernel_addr = 0x40080000`，cmdline 第三段 `64N2`，LK 自己发 `smc 0x82000200` 后跳 `0x40080000` | 原厂 LK 实测**永远按 32 位协议跳 `kernel_addr`**；现在能工作的路径是 `zimage64` shim：32 位入口 `0x40200000` → `smc 0x82000200`（`r1` = AArch64 入口，`r2` = 设备树，交给 ATF 后变成 `x0`） | 需要给 EDK2 加一个 32 位入口的 shim（`bootshim` / `zimage64` 的机制），再跳进 EDK2 的 SEC；社区 BootShim 只有 AArch64 版本 |
| 内存布局 | Mu-Silicium 的 a850lc：FD 基址 `0x40080000`、大小 2 MiB | LK 链接在 `0x41E00000`；boot 分区 16 MiB；LK 解压窗口 28 MiB | EDK2 的 FD 很小（Mu-Silicium 同类平台 2 MiB），放得下；基址要避开 LK 和 ATF / 保留内存 |
| 显示 | `SimpleFbDxe` 借用 LK 已经点亮的帧缓冲，SEC 里把 OVL 第 0 层设成不透明 | LK 帧缓冲在 `0xbf330000`（不是原厂设备树里的 `0x7F000000`）；本项目内核的 fbcon 已经能在启动时出画面 | 可直接沿用 `SimpleFbDxe` 做法；帧缓冲地址、分辨率、像素格式要从 LK 传下来的设备树里取（推断，待核对 LK 的 `mt_boot.c`） |
| 调试通道 | 多数机型有串口 | **没有串口** | 早期只能靠屏幕出字；Mu-Barley「日志写进 ramoops、重启后从 Linux 读」的做法正好对上本机的 `ram_console@43f00000` 保留区（推断可行，未验证） |
| PMIC | MT6771 用 MT6358；Mu-Silicium 已有 `MT6328PmicDxe` 骨架 | 本机是 **MT6328**（内核里是 `mt6328_battery`） | `PmicWrapperDxe` + `MT6735Pkg/PmicWrapperImplLib`（pwrap 寄存器偏移）和 `MT6328PmicDxe` 可直接用；稳压器和 RTC 要自己补（寄存器序列参考 U-Boot 的 MT6328 驱动） |
| 看门狗 / 复位 | TOPRGU，`ResetSystemLib` 用 `0x10212000` | 同一基址（本项目 shim 用它做 120 秒自愈） | `MT6735Pkg/Library/ResetSystemLib` 可直接用 |
| 存储 | Mu-Silicium 的 `MsdcDxe` 在 MT6768 / MT6789 上可用，SoC 相关部分（时钟、电源、GPIO、MSDC 代际差异）放在 `MsdcImplLib` | eMMC 在 MSDC0，TF 卡在 MSDC1（`0x11240000`）；主线的 `mtk-sd` 驱动在本机已经能读写 eMMC 并启动 Debian | `MsdcDxe` 的代际参数（`PAD_TUNE` 寄存器位置、async FIFO、busy check、stop-at-clk-fix、enhance RX、调谐步长）是按 Linux `mtk-sd` 的 compatible 表的方式拆出来的（推断，依据是 `MSDC_PLATFORM_INFO` 的字段），需要为 MT6735 写 `MsdcImplLib` 并逐项核对寄存器 |
| USB | MT6771 是 xHCI，`kesry/edk2-mt6771` 有主机栈 | 本机是 **MUSB**（`mediatek,mt6735-musb` @ `0x11200000`，PHY @ `0x11210000`） | 社区没有可用的 MUSB 主机驱动，这一块要从头写；参考实现：Linux `drivers/usb/musb/mediatek.c`、U-Boot 的 `drivers/usb/musb-new/mt6735.c`（GitHub 镜像 `LumiPlayground/u-boot`） |
| 启动介质 | rEFInd 放在 ESP | 分区表里已经留了 `p23`（ESP，512 MiB，留给 edk2） | 沿用 |

## 5. 「完整可用」的验收标准与缺口

用户的要求是完整可用的版本，不是测试版。按下表衡量，全部通过才算交付。

| # | 验收项 | 通过标准 | 现状 | 来源 / 做法 |
| --- | --- | --- | --- | --- |
| 1 | 进入 UEFI | `fastboot boot` 和刷入 boot 分区两种方式都能进 UEFI，屏幕显示、音量键 / 电源键可操作 | 无 | 32 位 shim + EDK2 SEC；`SimpleFbDxe`、`KeypadDxe`（Mu-Silicium 已有） |
| 2 | 显示 | UEFI 界面全程可见，Linux 启动后 fbcon 正常接管 | 无 | 同上 |
| 3 | eMMC | 能列出全部分区并读写 | 无 | `MsdcDxe` + MT6735 的 `MsdcImplLib` + MT6328 的 VEMC / VMC 稳压器 |
| 4 | TF 卡 | 能识别 FAT 和 ext4，能读写 | 无 | 同上（MSDC1） |
| 5 | 启动 Linux | 从 ESP 上的 rEFInd（或 GRUB）引导现有主线内核和 Debian 13 根分区；从 TF 卡也能引导 | 无 | 沿用 `kesry/edk2-mt6771` 的 ESP 打包 |
| 6 | USB 主机 | OTG 口接键盘可用，U 盘可读并启动安装介质 | 无 | 新写 MUSB 主机驱动（工作量与风险最大的一项） |
| 7 | 电源与时钟 | 显示电量和充电状态；RTC 时间正确；关机、重启、看门狗复位都可用 | 部分（只有复位和按键） | MT6328 稳压器、电量、RTC 驱动 |
| 8 | UEFI 变量 | 启动项、启动顺序重启后保留 | 无 | `VariableRuntimeDxe` + ESP 上的变量文件（Mu-Silicium 的做法） |
| 9 | 回退 | UEFI 出问题时不用拆机就能回到现有的直启 Linux 路径；超时自动启动默认项，不依赖有人在场 | 现有 `boot-linux-v168.img` 路径可用 | 上机前先 `fastboot boot` 验证；boot 分区里的 UEFI 默认项直接引导 Linux |
| 10 | 发布 | CI 产出 `boot-uefi.img`、`esp.img` 和安装文档，别人按文档能装 | 无 | 沿用 `kesry/edk2-mt6771` 的 CI 与文档结构 |

## 6. 可选路线

| 路线 | 做法 | 好处 | 代价 | 建议 |
| --- | --- | --- | --- | --- |
| A | 以 **Mu-Silicium** 为基底，新增 `V168Pkg`，补齐 `MT6735Pkg`（MSDC、时钟、RTC、稳压器、USB），加 32 位 shim | 唯一已有 MT6735 代码的项目，维护最活跃（最近一次推送 2026-12-22）；MSDC、PMIC 封装、显示、按键、启动管理器、变量存储都是现成的，只需补 SoC 相关部分 | Project Mu 的构建链较重（Python 构建、LLVM 工具链），CI 冷启动时间长；需要接受它的目录约定 | **推荐** |
| B | 以 **kesry/edk2-mt6771**（`edk2-mtk` 系）为基底 | 同一作者的完整样板，构建链简单，CI 和文档可以直接照搬 | 基底 `edk2-mt6771` 的驱动都是 MT6771 专用；`edk2-mtk` 已一年多不维护；MSDC、PMIC 都要重写 | 不推荐单独采用；它的打包、CI、文档做法并入路线 A |
| C | 用 `mt6735-mainline` 的 U-Boot 引导 Linux | 社区在这个 SoC 上最成熟的引导程序 | 不是 EDK2，不符合本项目目标；U-Boot 自身 2023 年后停更 | 不采用；只把它当作寄存器级参考 |

工作量估算（推断，按全部构建走 CI、没有串口、每轮实机验证靠屏幕和 `fastboot`）：第 1、2 项约 2–3 天；第 3、4、5 项约 1–2 周；第 6 项约 1–2 周，且不确定性最大；第 7、8、10 项约 3–5 天。合计 3–6 周。

## 7. 需要用户决定的事

1. **基底**：是否按路线 A（Mu-Silicium）走。
2. **USB 主机的范围**：它是最大的一块新工作。可以先交付不含 USB 的版本，再补 USB，但那段时间内第 6 项不达标；或者等 USB 一起做完再交付。
3. **安装位置**：UEFI 刷进 boot 分区（开机即进 UEFI），还是只放在 TF 卡 / `fastboot boot` 按需加载。

## 8. 来源

全部于 2026-12-23 访问。

- Mu-Silicium：<https://github.com/Project-Silicium/Mu-Silicium>；PR #2190 <https://github.com/Project-Silicium/Mu-Silicium/pull/2190>；MediaTek 支持的起点 PR #1781（2025-09-13）
- edk2-mtk：<https://github.com/linux-mediatek/edk2-mtk>（`next` @ `fdb0ef92`）
- edk2-mt6771：<https://github.com/kesry/edk2-mt6771>
- edk2-mt6739：<https://github.com/WolfLink115/edk2-mt6739>
- Mu-Barley：<https://github.com/officialmelon/Mu-Barley>
- MT6735 主线社区：<https://gitlab.com/mt6735-mainline>（`linux`、`u-boot`、`bootshim`、`pmaports`）
- MT6735 U-Boot 的 GitHub 镜像：<https://github.com/LumiPlayground/u-boot>（`drivers/usb/musb-new/mt6735.c`）
- 上游：<https://github.com/tianocore/edk2-platforms>（`Silicon/` 无 MediaTek）、<https://github.com/edk2-porting>（无 MediaTek 仓库）
