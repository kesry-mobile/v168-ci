# 10 · EDK2 移植设计与进度

- 日期：2026-12-23 起
- 目标：交付**完整可用**的 UEFI（不是测试版）。验收标准是 [9-edk2-mt6735-community-research.md](9-edk2-mt6735-community-research.md) 第 5 节的十条，全部通过才算完成。
- 源码：[kesry-mobile/edk2](https://github.com/kesry-mobile/edk2)（V168 自己的代码）；构建：v168-ci 的 `edk2` 工作流（`.github/workflows/edk2.yml`）。
- 结论口径：标「已验证」的是本机实测；其余是源码推导或构建结果。

## 1. 启动链

```
preloader（原厂）
  └─ LK（原厂，不改）：把 boot.img 的内核段加载到 0x40200000，按 32 位协议跳入
       └─ 入口 shim（AArch32，一页）         ← edk2 仓库 shim/V168BootShim.S
            └─ smc 0x82000200 → ATF 切到 AArch64，跳到 0x40201000，x0 = LK 的设备树
                 └─ EDK2 SEC → DXE → 启动管理器（Mu-Silicium 基底）
                      └─ ESP 上的引导程序加载 v168.dtb 和主线内核
```

为什么和社区机型不同：社区的 MT6735 / MT6771 / MT6739 移植都靠原厂 LK 自己切到 64 位；V168 的原厂 LK 实测不切（见 [3-64bit-chain.md](3-64bit-chain.md)、[7-不改LK启动Linux移植指南.md](7-不改LK启动Linux移植指南.md)），所以第一页放一个 32 位 shim。它和现在启动内核用的 `zimage64` 是同一个机制，那个机制已经在本机跑通。

shim 的第一个字在两种指令集下都是合法指令（AArch32 下跳到 32 位入口，AArch64 下是一条不碰 x0 的逻辑运算，第二个字再跳到 64 位入口）。即使以后 LK 改成走 64 位路径，同一个镜像也能用。

固件卷放在 shim 后面（`0x40201000`），不搬运：GenFv 会在固件卷的第一个字写一条跳到 SEC 入口的 AArch64 分支，所以跳到固件卷基址就是跳到 SEC。

### 镜像里必须带设备树（2026-12-25 实机发现）

原厂 LK 加载内核段时按 ARM zImage 的格式解析：从镜像偏移 `0x28` 和 `0x2c` 各读一个 32 位数，两者之差是「内核」的长度，设备树必须紧跟在后面，且开头是 FDT 魔数。找不到时 LK 打印 `Can't find device tree` 并停住，直到复位——**根本不会跳到入口程序**。第一版镜像这两个字段都是 0，所以实机表现为「无输出，随后重启」，固件里的任何代码都没有执行。

现在 `edk2/tools/bootimg.py` 在固件卷之后追加一个设备树，并填写 `0x28 = 0`、`0x2c = 固件卷结束处的偏移`。入口程序没有占用这两个位置，所以不受影响。`check` 会按 LK 的算法复核一遍，CI 因此能拦住这类问题。

### 三处必须一致的常量

打包时由 edk2 仓库的 `tools/bootimg.py` 核对，改了一处没改另一处会在构建阶段失败。

| 常量 | 值 | 写在哪里 |
| --- | --- | --- |
| `kernel_addr`（LK 的跳入地址） | `0x40200000` | `tools/bootimg.py` |
| 固件卷入口 | `0x40201000` | `shim/V168BootShim.S`、`overlay/Resources/Configs/v168.toml`、`v168Pkg/Library/MemoryMapLib` |
| 帧缓冲 | `0xBF330000`，720×1280，行距 2944 字节，32 位色 | `v168.dsc`、`MemoryMapLib`、`V168SerialPortLib`、`LkFrameBufferDxe` |

## 2. 内存布局（UEFI 阶段）

| 区域 | 地址 | 大小 | 用途 |
| --- | --- | --- | --- |
| UEFI Stack | `0x40000000` | 256 KiB | SEC 阶段的栈 |
| Boot Shim | `0x40200000` | 4 KiB | 入口 shim |
| UEFI FD | `0x40201000` | 4 MiB | 固件卷（基址、大小来自 `v168.toml`） |
| DXE Heap | `0x40601000` | 到 `0x43000000` | HOB、解压出的 DXE 卷、DXE 内存 |
| ATF Reserved | `0x43000000` | 192 KiB | ATF，保留 |
| Ram Console | `0x43F00000` | 64 KiB | 厂商 ram console，保留 |
| Persistent Log | `0x43F10000` | 64 KiB | Linux ramoops 控制台区，**不带缓存**映射；DEBUG 日志写到这里 |
| Pstore Reserved | `0x43F20000` | 到 `0x43FF0000` | ramoops 其余分区（内核崩溃记录），保留 |
| Mini Dump | `0x43FF0000` | 64 KiB | 保留 |
| LK Device Tree | `0x4E000000` | 2 MiB | LK 准备的设备树，保留 |
| Modem / Consys Reserved | `0x78000000`、`0x7E000000`、`0x7F800000` | 见 `MemoryMapLib.c` | 与本机设备树的 `reserved-memory` 一致，保留 |
| Display Reserved | `0xBF330000` | 0xC90000 | LK 点亮的帧缓冲 |

MMIO 区（GIC、infracfg、pwrap、pericfg、按键、scpsys、pinctrl、TOPRGU、EMI、apmixed、CPUXGPT、topckgen、UART0、USB、MSDC0/1、mmsys、OVL）见 edk2 仓库 `overlay/Platforms/V168/v168Pkg/Library/MemoryMapLib/MemoryMapLib.c`。

## 3. 源码结构

edk2 仓库只放 V168 自己的代码，不复制上游：

| 路径 | 内容 |
| --- | --- |
| `UPSTREAM.toml` | 上游仓库与固定提交；允许被 overlay 覆盖的上游文件名单 |
| `overlay/Platforms/V168/v168Pkg/` | 平台包：`v168.dsc`、`v168.fdf`、`DeviceBuild.py`、`Include/`、`Library/`（内存表、按键、调试输出）、`Drivers/LkFrameBufferDxe` |
| `overlay/Resources/Configs/v168.toml` | 上游 `build_uefi.py` 读取的固件卷基址与大小 |
| `shim/` | 32 位入口 shim 及其自检 |
| `tools/prepare.py` | 取上游、初始化子模块、叠 overlay |
| `tools/bootimg.py` | 打包 `boot-uefi-v168.img` 并自检 |
| `patches/` | 对上游文件的补丁（目前为空） |

## 4. 调试通道与回退

**没有串口**，所以：

1. DEBUG 构建把日志写到屏幕（LK 的帧缓冲）。上游的 `FrameBufferSerialPortLib` 按「宽 × 每像素字节数」算行距，在 V168 上每行差 64 字节，画面会斜；V168 用自己的 `V168SerialPortLib`，按 2944 字节的行距画。
2. 同一份日志同时追加到 Linux ramoops 的控制台区（格式与内核 `persistent_ram` 相同）。这块内存映射成不带缓存的，所以看门狗复位或进入内核都不需要回写。设备重启进 Linux 后读 `/sys/fs/pstore/console-ramoops-0`（systemd 会搬到 `/var/lib/systemd/pstore/`）。
3. 屏幕出字之前的阶段（ATF 切换、SEC 第一条指令）没有任何输出，只能靠结果判断：屏幕有没有被清屏并出现版本号。

回退：

- 上机验证先用 `fastboot boot boot-uefi-v168.img`，只在内存里启动，不动 boot 分区。卡死时长按电源键重启，设备照常进入 boot 分区里的系统。
- 确认可用后再刷 boot 分区。刷入后如果 UEFI 起不来，用按键组合进入原厂 LK 的 fastboot，`fastboot boot boot-linux-v168.img` 或刷回直启 Linux 的 boot 分区，不需要拆机。

## 5. 已知差异与待核对

| 项 | 现状 | 核对方法 |
| --- | --- | --- |
| ATF 交接时的状态 | **不需要假设**（2026-12-23 核对源码）：EDK2 的 `SecEntry` 一进来就自己关 D-cache、作废 I-cache、再开 I-cache，`_ModuleEntryPoint` 同时处理 EL1 和 EL2 两种情况，然后才设置栈。本机已验证能工作的 zimage64 也是这么做的（`mmu.c` 先读 `sctlr`、同时支持 EL1/EL2），所以 ATF 返回时 MMU 和缓存处于什么状态都不影响 SEC 启动 | 第一次实机启动：SEC 能出字即成立 |
| 按键映射 | 电源 = MT6328 PWRKEY，音量上 = MT6328 HOMEKEY，音量下 = 按键矩阵第 0 位（原厂设备树确认） | 实机按三个键，看启动管理器有没有反应 |
| 固件卷大小 | 4 MiB，目前只用到显示和按键 | 加存储、USB 驱动后看是否够用 |
| `Persistent Log` 在复位后是否保留 | 取决于本机预热复位时 DRAM 是否保持（内核的 ramoops 依赖同一件事） | 第一次实机启动后读 `console-ramoops-0` |

### 5.1 入口链的离线核对（2026-12-23）

没有真机时，对 CI 产出的固件卷和 LK 源码做了三项核对，结论都是「一致」：

1. **固件卷头**：`SILICIUM_UEFI.fd` 偏移 `0x28` 处是 `_FVH`，长度 4 MiB，块表 1024 × 4 KiB；第一个文件是 SEC 核心（类型 0x03）。
2. **复位向量**：固件卷第一个字 `0x140024b6` 是 AArch64 的 `B` 指令，跳到卷内偏移 `0x92d8`（物理地址 `0x4020A2D8`）；那里是一条跳到 `0x9250` 的 `B`，而 `0x9250` 开始的代码是 EDK2 SEC 的典型入口序列（先读 `mpidr_el1` 判断主核，再跳到模块入口）。所以 shim 把地址交到 `0x40201000` 后，执行的第一条指令就是 SEC 的入口。
3. **ATF 的调用约定**：LK 的 `jumparch64_smc`（`arch/arm/exceptions.S`）把寄存器排成 `r0 = 0x82000200`、`r1 = 目标地址`、`r2 = 参数`、`r4 = 1` 后执行 `smc #0`。V168 的入口 shim 传的正是这组值（`r1 = 0x40201000`，`r2` 保留 LK 给的设备树），与 LK 自己走 64 位路径时的约定一致。

入口链剩下的不确定性在 ATF 这一边。2026-12-23 按联发科公开的 ATF 源码（`plat/mediatek/common/mtk_plat_common.c`、`mtk_sip_svc.c` 和手机平台 `mt6795/bl31_plat_setup.c`）核对了 `0x82000200` 的处理，结论如下：

- **目标地址没有对齐或范围检查**。`boot_to_kernel` 只在 `pc == 0` 时拒绝；`0x40201000` 和 zimage64 用的 `0x40200014` 都能被接受。之前担心的「ATF 可能对地址有额外要求」可以排除。
- **寄存器映射**：LK 的 `r1` 是跳转目标，`r2` 成为固件的 **x0**，`r3` 成为 x1，`r4` 非 0 即按 64 位内核处理。所以 shim 原样保留 LK 给的 `r2`，设备树指针就会出现在固件的 x0 里。
- **进入的异常等级**：硬件实现了 EL2 就进 EL2，否则进 EL1；异常全部关闭。EDK2 的 `_ModuleEntryPoint` 两种情况都处理。
- **这个 SMC 只生效一次**（`kernel_boot_once_flag`）。固件里若要再靠它切换是不行的，V168 的固件不依赖这一点。

依据的范围：本机 `tee1.img` 是 2017 年 9 月构建的 ATF（v1.0 debug），没有它的精确源码。上面核对的是联发科同一时期公开的代码。已在本机 `tee1.img` 和 `tee2.img` 里确认存在 `bl31_prepare_kernel_entry`、`bl31_plat_get_next_kernel64_ep_info`、`el3_exit` 这几个函数名，以及这段代码打印的日志字符串（`Kernel_EL2`、`Kernel is 64Bit`、`BL3-1: Next image address`、`BL3-1: Next image spsr`）——日志字符串逐一对应，说明本机这份 ATF 的这段逻辑与我读到的公开实现是同一个版本。但没有做反汇编逐指令比对，最终仍以真机结果为准。

## 6. 里程碑

| # | 里程碑 | 完成标准 | 状态 |
| --- | --- | --- | --- |
| M1 | CI 编译通过并出包 | `edk2` 工作流绿色，`boot-uefi-v168.img` 通过自检 | **已完成**（2026-12-23，run 51283709572）：`boot-uefi-v168.img` 4,200,448 B，sha256 `45ebf70c…0fbe9`；含 MSDC、MT6328、I2C/NCP1854、MUSB 驱动 |
| M2 | 实机进入 UEFI | `fastboot boot` 后屏幕出现 UEFI 界面，三个按键可用 | 未开始（镜像已就绪，等上机） |
| M3 | 存储与引导 Linux | eMMC 和 TF 卡可读写；从 ESP 引导现有主线内核和 Debian 13 | 驱动已编译进固件，未验证 |
| M4 | USB 主机 | MUSB 主机驱动；键盘、U 盘可用 | 驱动已编译进固件，未验证 |
| M3b | ESP 镜像 | CI 产出 `esp-v168.img`（GRUB + 设备树 + 内核），通过内容自检 | **已完成**（2026-12-23，run 51295993716）：64 MiB FAT32，`EFI/BOOT/BOOTAA64.EFI`（GRUB standalone）、`EFI/BOOT/grub.cfg`、`boot/vmlinuz`、`boot/v168.dtb`；未上真机 |
| M5 | 完整版 | 电量、RTC、变量持久化、关机重启；发布包与安装文档 | 未开始 |

M5 的各项状态（2026-12-23）：电量显示、RTC、变量重启后保留、关机 / 重启（走 MT6735 的看门狗复位库，已确认编进固件、不依赖启动服务）的代码都在固件里；安装包（`v168-uefi-release` 产物）和安装文档已由 CI 产出。**这些都还没有在真机上验证过**，M5 的完成标准是真机验证通过。

## 7. 变更记录

| 日期 | 内容 |
| --- | --- |
| 2026-12-23 | 调研完成、选型定为 Mu-Silicium；建立 edk2 仓库结构、V168 平台包、入口 shim、CI 工作流 |
| 2026-12-23 | M1 完成：CI 全绿并出包。途中解决的问题：mono/NuGet 依赖（用 `tools/nuget-shim/mono` 代替）、stuart 预构建插件要求平台包有 `.dec`、`DeviceBootManagerLib` 需要 `PcBdsPkg.dec`、shim 的 `smc` 需要 `-march=armv7ve`（源文件里不能再写 `.arch`）、子智能体生成的 FILE_GUID 少一个连字符 |
| 2026-12-23 | 加入 MT6328 实时时钟库（`Mt6328RtcLib`，替换上游每次开机从 2019 年开始的空实现）；CI 增加 `esp` job，产出 ESP 镜像。ESP 打包踩的坑：Ubuntu 源没有 `grub-efi-arm64-bin`，改为直接解包 Debian 的包；GRUB 的 ext4 支持在 `ext2.mod` 里、`devicetree` 命令在 `fdt.mod` 里（Debian 的 arm64 GRUB 没有 `devicetree.mod`）；`mcopy` 不加 `-s` 不会复制子目录，第一版镜像没有 `EFI/BOOT` 而 CI 照样报了成功——现在 `mkesp.sh` 用 `mdir` 自检三个关键文件 |

## 8. 已集成的驱动（都只过了编译，没有上过真机）

| 驱动 | 位置 | 做什么 | 依据 |
| --- | --- | --- | --- |
| `MsdcDxe`（上游复制件，修了 bug）+ `MsdcImplLib` | `overlay/Silicon/MediaTek/MT6735Pkg/` | eMMC（MSDC0）和 TF 卡（MSDC1）；上游复制件修了 PIO 写路径的 FIFO 计数 bug，所有等待加了上限 | 同目录 `UPSTREAM-CHANGES.md`、`FACTS.md`、`RISKS.md` |
| `Mt6328PmicDxe` | `overlay/Platforms/V168/v168Pkg/Drivers/` | MT6328 稳压器（TF 卡电源 `ldo_vmch`/`ldo_vmc`、eMMC `ldo_vemc`）、电源键、Home 键 | 寄存器值对照主线 `mt6328-regulator.c` 与厂商 `upmu_hw.h` |
| `Mt6735I2cLib` + `Ncp1854Lib` | `overlay/Silicon/MediaTek/MT6735Pkg/Library/` | I2C1 轮询驱动；开关 NCP1854 充电芯片的 OTG 5 V（USB 主机模式的 VBUS） | 同目录 `FACTS.md`、`RISKS.md` |
| `MtkMusbHostDxe` | `overlay/Platforms/V168/v168Pkg/Drivers/` | MUSB 主机控制器（`EFI_USB2_HC_PROTOCOL`），PIO 控制 / 批量 / 中断传输 | 参考主线 `musb/mediatek.c`、厂商 3.10 驱动、U-Boot musb-new；没有 DESIGN.md / RISKS.md（子任务中断） |
| `Mt6328RtcLib` | `overlay/Platforms/V168/v168Pkg/Library/` | MT6328 实时时钟（`RealTimeClockLib`）：BCD、以 1968 为 0 年、写保护两步解锁、写后等待忙位清零、读前重载 | LK 平台头 `mt_rtc_hw.h`（地址与位）、厂商 `mtk_rtc_hal_common.c`（序列）、`mtk_rtc_common.c`（1968 基年） |
| `Mt6328BatteryLib` | `overlay/Platforms/V168/v168Pkg/Library/` | 电池电压（AUXADC BATSNS 通道）、充电器是否接入（CHRDET）、粗略电量百分比；启动管理器显示一行 | 本机主线 `mt6328_battery.c`（寄存器序列、电压换算、电压—电量表） |

MT6735 的 pinctrl 布局与上游 `GpioDxe` 假设的不同（每脚 3 bit、每个寄存器 10 脚、没有 set/reset 寄存器），所以这些驱动都直接对 `0x10211000` 做读-改-写，不经过 `MtkGpio` 协议。

## 8.1 UEFI 变量的持久化

上游把 UEFI 变量放在普通内存里（`PcdEmuVariableNvModeEnable = TRUE`），每次开机都回到默认值：启动顺序、超时等设置都留不住。V168 把变量存储区指到一段**重启后内容会保留**的 DRAM：

- 位置：`0x43FF0000`，64 KiB（厂商设备树的 `minirdump-reserved-memory`，本机内核的内存表里叫 "UEFI Variable Store"，运行时数据）。
- 机制：EDK2 变量驱动支持 `PcdEmuVariableNvStoreReserved`——指向一段固定内存，启动时校验存储头（大小、签名、格式、状态），有效就沿用，无效（第一次开机、内容被破坏）就重新初始化。这与 preloader 对 ram_console 的「签名匹配才保留」做法一致。
- 限制：preloader 和 LK 在正常启动时不碰这块内存，所以 **UEFI → 重启 → UEFI** 能保留变量；但断电或冷启动会丢失。内核崩溃时 AEE 的 minirdump 会写这块内存，也会覆盖变量——这是有意的取舍：崩溃后 UEFI 变量回到默认值，不影响启动。真正的持久化（写到 ESP 上的文件）要等 eMMC 驱动在真机上验证后再做。

## 9. ESP 与引导 Linux

CI 的 `esp` job 产出 `esp-v168.img`（FAT32，64 MiB），刷到设备上 partlabel 为 `esp` 的分区：

| 文件 | 内容 |
| --- | --- |
| `EFI/BOOT/BOOTAA64.EFI` | GRUB standalone：配置和用到的模块都嵌在里面，不依赖 ESP 上的模块目录，也不依赖 UEFI 变量（本机第一次启动时变量是空的） |
| `EFI/BOOT/grub.cfg` | 和嵌入的配置内容相同，放在外面方便看；改它不会生效，改 `edk2/tools/grub-standalone.cfg` 后重新生成 |
| `boot/vmlinuz` | 主线内核 `Image`（来自 `v168-build` 产物）；内核没有开 EFI stub，由 GRUB 的 `linux` 命令加载 |
| `boot/v168.dtb` | 设备树，GRUB 用 `devicetree` 命令传给内核 |

内核命令行写在 `grub-standalone.cfg` 里，与直启 Linux 的 `boot-linux-v168.img` 一致（`console=… mtk_wdt.nowayout=1` 加上 `root=PARTLABEL=linux`）。走 zimage64 shim 启动时参数来自设备树的 `/chosen/zimage64,cmdline-override`，那条路在 UEFI 下用不上。

GRUB 怎么找引导介质：先找卷标为 `ESP` 的分区（eMMC 上的 p23），找不到就在所有分区上找 `/boot/vmlinuz`。把 `esp-v168.img` 原样写到 TF 卡（卷标也是 ESP）也能引导，这就是 TF 卡引导路径。两处的根分区都是 `PARTLABEL=linux`。
