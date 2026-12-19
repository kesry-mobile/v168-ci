# 1 · LK 能否引导 64 位内核

- 探查对象：V168（MediaTek MT6737T，**64 位 SoC**；原厂 Android 6 为 32 位用户态/32 位内核）原机引导链
- 探查日期：2026-12-16
- **结论（历史记录；2026-12-17 已用重建 LK + `fastboot boot` 重新测试）：** 原机 LK 不能；重建 LK 见 `lk/README.md`。 只按源码/镜像/社区资料分析时曾判断“机制上可行”，但项目此前在实机上试过 64 位引导，**LK 没有成功引导 64 位内核**——本机 LK 属于社区所说的 “broken bootloader”（忽略 bootopt 第三段，内核始终 AArch32）。当时实验参数未留档：复测需同时满足「bootopt 第三段 `64N2`、`kernel_addr=0x40080000`（512 KiB 对齐）、arm64 镜像」三个条件，否则可能把参数错误误判为 LK 不支持。
- 因此不再尝试直改 bootopt，改走**重建 LK**（后改为「按内核镜像类型自适应 32/64 位」，见 `lk/README.md`）。(2026-12-17 修正：**`fastboot boot` 实际可用**，之前的「不可用」结论作废；原 Android 系统仍是崩坏状态。)
- 第 2、3 节的机制与证据予以保留，用于解释“为什么理论上可行、实机却不行”，以及 bootshim 依赖哪些前提。

## 0. 2026-12-17 实机补充（重建 LK 路线暂停）

- 用 `SoCXin/MT6737` 通用工程重建的 `lk_64.bin`（含双启动补丁）实机刷入后**反复重启、无 logo**，
  已用 SP Flash Tool 深刷回原机 `android/lk.img` 恢复。判断为重建 LK 与 V168 板级
  （bootarg/DRAM/PMIC/DCT/preloader 兼容性）不匹配，不是 LCM 问题。
- 新验证思路：**原机 LK + 64 位布局 boot.img**。原机 LK 的 bootopt 固定偏移解析对
  `bootopt=64S3,32N2,64N2` 恰好命中（`0x12` 落在 `64N2` 的 `'6'`），且我们的
  `kernel_addr=0x40080000` 满足 512 KiB 对齐 → 原机 LK 的 `while(1)` 陷阱不会触发，
  理论上可以直接启动 arm64 内核（走 flash boot，不走 `fastboot boot`）。
- 因此优先级改为：先 `fastboot flash boot boot.img` 用原机 LK 验证 64 位；重建 LK 仅作为
  原机 LK 确实不行时的备选（需要更接近 V168 的 LK 源码或二进制 patch）。

## 1. 引导链与本机镜像证据

本机备份在 `android/`：`lk.img`（引导器）、`tee1/tee2.img`（ATF/TEE）、`boot.img`（Android boot image v0）。

| 镜像 | 关键信息 | 说明 |
| --- | --- | --- |
| `boot.img` | cmdline `bootopt=64S3,32N2,32N2`；kernel_addr `0x40008000`；ramdisk_addr `0x44000000`；tags_addr `0x4e000000`；页大小 2048 | 当前是 32 位内核布局（第三段 `32N2`） |
| `lk.img` | 含字符串 `bootopt=`、`Warning! No bootopt info!`、`64 bit kernel can't boot at g_boot_hdr->kernel_addr=0x%08x`、`[LK]jump to K64 0x%x`、`Do nothing now! wait for SMC done`（另：`smc jump` 只在源码里，未编入本机镜像）；平台代码路径 `platform/mt6735/platform.c` | LK 编入了 K64 分支，且平台是 mt6735 系（MT6737T 同族） |
| `tee1/tee2.img` | ATF `v1.0(debug)`，`Built : 18:58:10, Sep 11 2017`；符号 `bl31_plat_get_next_kernel64_ep_info`、`el3_exit`、`MTK_SIP_KERNEL_WDT`；代码路径 `lib/aarch64/xlat_tables.c`、`lib/cpus/aarch64/cpu_helpers.S` | ATF 是 **AArch64** 构建，具备“下一个 64 位内核入口”的处理能力 |

三者合起来说明：本机引导链 = 32 位（AArch32）preloader/LK → SMC → AArch64 BL31（EL3）→ 按 bootopt 决定以 AArch32 或 AArch64 进入内核。注意 SoC（MT6737T = 4×Cortex-A53，ARMv8-A）本身是 64 位，32 位只是原厂软件的选择。

## 2. 机制

`bootopt` 是逗号分隔的三段，依次描述 **安全监控器 / 引导器 / 内核** 的运行模式，每段 = 位数 + 世界（S=Secure / N=Normal）+ 异常级：

```
bootopt=64S3,32N2,64N2
         │    │    └── 内核：AArch64 / Normal / EL2（Linux arm64 标准入口）
         │    └─────── 引导器（LK）：AArch32 / Normal / EL2
         └──────────── 安全监控器（ATF）：AArch64 / Secure / EL3
```

- preloader 读前两段决定 SM 与 LK 的运行模式（本机是 64S3、32N2，与现状一致，**不要改动前两段**）。
- LK 读第三段：`platform_parse_bootopt()` 在 `bootopt=` 之后固定偏移 `0x12`（即第三段）判断 `64` / `32`，置 `g_is_64bit_kernel`。
- 第三段为 64 时，LK 走 `lk_jump64()` → `jumparch64_smc()`，发 SMC（功能号 `0x82000200` = `MTK_SIP_KERNEL_BOOT_AARCH32`）把控制权交给 ATF，由 ATF 完成 EL3 → EL2 的 AArch64 跳转，此后 LK 就地死等（`Do nothing now! wait for SMC done`）。
- 64 位路径要求 `kernel_addr` 512 KiB 对齐（`kernel_addr & 0x7FFFF == 0`），否则 LK 打印 `64 bit kernel can't boot ...` 并死循环；`0x40080000` 满足，而当前的 `0x40008000` 不满足。

## 3. 社区证据

| 来源 | 关键内容 |
| --- | --- |
| [SoCXin/MT6737](https://github.com/SoCXin/MT6737)（MT6737 LK 源码镜像）`app/mt_boot/mt_boot.c` | `platform_parse_bootopt()` 判第三段；`lk_jump64()` → `jumparch64_smc()`；`boot_linux_fdt()` 内 64 位对齐检查与 `[LK]jump to K64` 打印 |
| 同上 `arch/arm/exceptions.S` | `jumparch64_smc`：`ldr r0, =0x82000200`（`MTK_SIP_KERNEL_BOOT_AARCH32`）→ `smc #0`；另有 `jumparch64`（暖复位换 AArch64）实现 |
| [lanlanpy/mt6735_bootloader](https://github.com/lanlanpy/mt6735_bootloader) | MT6735 的同一套 LK 代码，K64 逻辑一致 |
| [LineageOS-MediaTek/android_device_unihertz_jellypro](https://github.com/LineageOS-MediaTek/android_device_unihertz_jellypro) `BoardConfig.mk` | 同平台设备 **MT6737T**（Unihertz Jelly Pro）：`TARGET_ARCH := arm64`、`TARGET_KERNEL_ARCH := arm64`、`BOARD_KERNEL_BASE := 0x40000000`、`BOARD_KERNEL_OFFSET := 0x00080000`、cmdline `bootopt=64S3,32N2,64N2` — 同类设备已用这套参数跑 64 位内核（同类设备，非本机） |
| [MediaTek-Labs/common-kernel-4.19](https://github.com/MediaTek-Labs/common-kernel-4.19) `build-howto.txt` | 官方打包命令：`--cmdline "bootopt=64S3,32N2,64N2" --base 0x40000000 --kernel_offset 0x00080000` |
| [mt6735-mainline/BOOTSHIM](https://github.com/external-mirrors/mt6735-mainline-bootshim)（GitLab `mt6735-mainline` 的镜像） | 解释 bootopt 三段语义与 SMC 换 AArch64 的机制；并指出**部分 MT6737T 设备的 stock bootloader 是 broken 的**（如 Samsung Galaxy Grand Prime+），改第三段无效、内核始终 AArch32，需要 bootshim |

社区同族项目 [mt6735-mainline](https://github.com/external-mirrors/mt6735-mainline-linux)（GitLab `mt6735-mainline`）维护着 MT6735 的 arm64 主线内核（分支 `mt6735-stable-6.19.y`、`mt6735-stable-7.0.y`、`mt6735-staging`）、U-Boot 与 pmaports，可直接借鉴设备树与驱动适配。

## 4. 本机现状与目标参数的差异

> 本节只解释机制与参数差异；本机实测结论见文档开头——直改 bootopt 不可行，需 bootshim。

| 参数 | 现状（32 位） | 64 位目标 |
| --- | --- | --- |
| `bootopt` 第三段 | `32N2` | `64N2` |
| kernel_addr | `0x40008000`（kernel_offset `0x8000`） | `0x40080000`（kernel_offset `0x80000`，512 KiB 对齐） |
| 内核格式 | arm32 zImage | arm64 `Image.gz` + dtb（`Image.gz-dtb`） |
| 设备树 | 3.18 厂商 dtb | 主线 arm64 dts（需自建 mt6737 dtsi，见第 6 节风险） |
| 其余 boot.img 字段 | base `0x40000000`、ramdisk `0x44000000`、tags `0x4e000000`、页 2048 | 保持不变 |

## 5. 实施路径（2026-12-16 按实测调整）

**已排除：直改 bootopt 走 64 位。** 实机试验中改第三段后 LK 仍未切到 AArch64（社区对 MT6737T 的 Samsung Grand Prime+ 有同样记录）；当时是否同时把 `kernel_addr` 调到 `0x40080000` 没留档，复测时需三者同时满足（见文档开头）。

**路径 A（主路线）：重建 LK（lk_64.bin）+ arm64 内核**

不用 bootshim，直接修 LK 的两处问题后重新编译（补丁见 `lk/patches/`，构建见 `.github/workflows/lk.yml`）：

1. `platform_parse_bootopt()` 固定偏移 `0x12` 改为按逗号解析第三段；
2. 64 位路径遇到 `kernel_addr` 非 512 KiB 对齐时，不再 `while(1)` 死循环，而是把解压/入口地址上移到 `0x40080000`。

原机 `boot.img` 的 `kernel_addr=0x40008000` 恰好会撞上第 2 个 trap —— 这很可能就是当年"改 bootopt 后 64 位不起来"的真因（假阴性）。`lk_64.bin` 用于验证这个假设；链路与刷写顺序见 [3-64bit-chain.md](3-64bit-chain.md)。

**路径 B（备选）：bootshim + 社区 mainline 内核**

社区 bootshim 是一小段 AArch32 代码，放在 boot.img 的 kernel 位置：它自己发 `MTK_SIP_KERNEL_BOOT_AARCH32` SMC，让 CPU 切到 AArch64 后跳到附加在它后面的程序（arm64 内核或 U-Boot）。

- 参考实现：[mt6735-mainline/bootshim](https://github.com/external-mirrors/mt6735-mainline-bootshim)。`main.S` 只有一条 SMC；`SConstruct` 里的默认值 `aarch32_base = 0x40004000`、`aarch64_base = 0x40008000` 是社区默认布局，**需按 V168 的 boot.img 布局改写**（本机 kernel_addr = `0x40008000`，AArch64 目标地址要另选，避开 LK 期望区）。
- 若镜像超过 boot 分区容量（分区 16 MiB，原镜像有效段 7688192 字节（约 7.3 MiB），有余量但 arm64 内核可能更大），则 shim 后接 U-Boot，由 U-Boot 从存储加载内核 —— 与 mt6735-mainline 相同。

**路径 C（保底）：32 位主线**

保持 `bootopt=...,32N2` 与 `kernel_addr=0x40008000`，编译 armv7 内核。代价：社区 mt6735-mainline 只做 arm64，armv7 侧几乎没有可复用的 dts/驱动。

**刷写通路现状（决定能不能验证）**

| 方式 | 状态 |
| --- | --- |
| `fastboot boot`（临时启动、不写分区） | **不可用** |
| `fastboot flash boot`（写 boot 分区，可回滚） | **可用**（用户确认）→ 新内核实验走这条 |
| `fastboot flash lk`（刷自编译 LK） | 未实测（fastboot 已可用，lk 分区存在；高×风险，回滚用 `android/lk.img`） |
| MTK 下载模式 + SP Flash Tool | 需 preloader，`android/` 未备份 preloader，暂不采用 |
| 走原 Android 系统刷写 | 原系统已崩坏，不可依赖 |

## 6. 风险与待验证

- **本机 LK 响应第三段？** 已实机验证：不响应（broken bootloader），因此直改 bootopt 的路线被放弃。
- **刷写与回滚通路**：`fastboot boot` 不可用、原 Android 系统已崩坏；`fastboot flash boot` 已确认可用（回滚用原 `android/boot.img`）。刷 LK 仍是高风险动作（刷坏后可能只能靠 MTK 下载模式/测试点，preloader 未备份），需先做好回滚预案。
- **bootshim 参数**：社区 bootshim 的默认值 `0x40004000`/`0x40008000` 只是它自己样例设备的布局，V168 的 `kernel_addr=0x40008000`，AArch64 目标地址与 shim 长度都要重新算；需要交叉验证内存布局（`0x43000000` 起是 ATF 保留区，不能踩）。
- **主线设备树**：主线（`torvalds/linux`）当前**没有** mt6737 / mt6735 的 dts（`arch/arm*/boot/dts/mediatek` 均无），需自建 dtsi 或基于 `mt6735-mainline` 的树移植；社区树已有 mt6735，mt6737 需补差异（原机 dts 见 `artifacts/boot/dtb/dtb0.dts`，可作适配起点）。
- **64 位下的固件生态**：本机 Android 6 是 32 位用户态，TEE/VPL/modem 固件在 64 位内核下是否正常未知；DRM/LCM/充电等驱动适配量不小。
- **回滚**：只动 `boot` 分区、不动 `lk`/`tee`；每次实验前保留 `android/boot.img`（原镜像），并确认可刷回。

### 6.1 实机验证记录

| 日期 | 试验 | 结果 |
| --- | --- | --- |
| 2026-12-16 之前（项目历史） | 尝试用 64 位内核 + `bootopt=64S3,32N2,64N2` 引导 | 失败，LK 未进入 64 位内核（本机 LK 为 broken bootloader） |
| 2026-12-16 | 探查 `fastboot boot` 作为无风险验证方式 | 不可用（设备侧不支持该命令；本机也没有 fastboot 工具，未能在容器内复测） |
| 2026-12-16 | 原 Android 系统状态 | 已崩坏，无法作为刷写/调试环境 |

## 7. 参考链接

- LK 源码镜像（MT6737）：<https://github.com/SoCXin/MT6737>
- LK 源码镜像（MT6735）：<https://github.com/lanlanpy/mt6735_bootloader>
- 同平台 MT6737T 设备 arm64 配置：<https://github.com/LineageOS-MediaTek/android_device_unihertz_jellypro>
- MediaTek 官方内核打包说明：<https://github.com/MediaTek-Labs/common-kernel-4.19>
- MT6735 mainline 社区（内核 / U-Boot / bootshim / pmaports 镜像）：<https://github.com/external-mirrors/mt6735-mainline-linux>、<https://github.com/external-mirrors/mt6735-mainline-u-boot>、<https://github.com/external-mirrors/mt6735-mainline-bootshim>

## 原机 LK 的 K64 路径（2026-12-17 反汇编确认，镜像基址 0x41E00000）

对 `android/lk.img`（body 偏移 = 地址 − 0x41E00000）做 Thumb-2/ARM 反汇编，确认原机 LK
**自带完整 K64 路径**，且各检查点都能对上我们的 `boot.img`：

| 代码地址 | 作用 |
| --- | --- |
| `0x41E197B0` | `platform_parse_bootopt`：在 boot_img_hdr 的 cmdline（偏移 `0x40`）里找 `"bootopt="`；找到后比较 **cmdline+0x12（第三段）** 的前 2 字节：`"64"` → 把全局标志（GOT 槽 `0x2c8` 指向的变量）置 1，`"32"` → 保持 0 |
| `0x41E01CDC` | 唯一调用 `platform_parse_bootopt` 的地方（平台初始化）——所以标志只在启动时按 **boot 分区** cmdline 定一次；`cmd_boot`（`fastboot boot`）**不**重新解析 |
| `0x41E19960` | `boot_linux_fdt`：按标志打印 `"64Bit"`/`"32Bit"` |
| `0x41E1A24A` | 64 位对齐检查：`kernel_addr & 0x7FFFF != 0` → 打印 `64 bit kernel can't boot at g_boot_hdr->kernel_addr=0x%08x` 并 `while(1)`（我们的 `0x40080000` 通过） |
| `0x41E19F00` | 解压调用：`decompress(in=scratch, out=kernel_addr, inlen=kernel_size, outlen=0x1C00000)`（`mov.w r3,#0x1c00000`）——**28 MiB 上限**；失败打印 `decompress kernel image fail!!!` 后 `while(1)`（`0x41E19F18`） |
| `0x41E1992C` | `lk_jump64`：打印 `[LK]jump to K64 0x%x`，然后 `blx 0x41E1841C` |
| `0x41E1841C` | SMC 包装：`r0=0x82000200`，`smc #0` 后死循环（ATF 切 AArch64） |
| `0x41E1A4C8` | 32 位跳转：`blx sl`（entry=`sl`，r1=tags，r2=dtb） |

`cmd_boot`（`fastboot boot`）里能看到 `"cmd_boot,boot_hdr = NULL"`（`0x3BE70`）和
`"incomplete bootimage"`（`0x3BF10`）两个字符串引用（`0x41E1BD7A`、`0x41E1BD70` 附近）。

**结论**：之前实机失败（回 Android）是因为 `Image` 33.7 MiB > 解压上限 28 MiB
（`decompress kernel image fail!!!` → 死循环 → 看门狗复位）；换成 `v168_bringup_defconfig`
裁剪后的 22.9 MiB `Image`（`boot.img` 12.79 MB）后，原机 LK 的 K64 路径各项检查都能过，
**不需要 patch LK**，用 `fastboot flash boot boot.img`（boot 分区 cmdline 是 `64N2`）即可。

**要 patch 原机 LK 的唯一理由**：让 `fastboot boot`（不刷 boot 分区）也能引导 arm64 镜像。
需要在 `cmd_boot` 里调用 `platform_parse_bootopt`（`0x41E197B0`）解析下载镜像的 cmdline，
并确保 `g_boot_hdr` 指向下载缓冲；这是后续可选项，不是 64 位启动的必要条件。

## 原机 LK 的 `cmd_boot`（`fastboot boot`）为什么不认 64 位（2026-12-17 反汇编）

`cmd_boot` 在 `0x41E1BAC0`（`push.w {r4..lr}; sub sp,#0x74`）：

| 地址 | 行为 |
| --- | --- |
| `0x41E1BAD6` | `malloc(0x260)` 拷一份 fastboot 下载的 boot_img_hdr 到 `r4` |
| `0x41E1BC38`~`0x41E1BC52` | 读 64 位标志（GOT 槽 `0x2c8` → 变量 `0x41E581B0`）决定内核拷到哪：标志≠0 拷到 `0x45000000`（`0x41E1BC58`），标志=0 拷到 `hdr->kernel_addr`（`0x41E1BDB2`） |
| `0x41E1BD0A`~`0x41E1BD10` | 写 `g_boot_hdr`（GOT 槽 `0x1ac` → 变量 `0x41E58198`）= `r4` ✅ |
| `0x41E1BC96` | `mov.w r8, #0`，随后 `0x41E1BD14` 把 `r8` 写进另一个全局（GOT 槽 `0x220` → `0x41E50830`，是 boot mode，不是 64 位标志） |
| `0x41E1BD6A` | `bl 0x41E1A6C4` → `boot_linux_fdt(0x41E19960)` |

**结论**：`cmd_boot` 只设 `g_boot_hdr`，**从不设 64 位标志**；而 `platform_parse_bootopt`
（`0x41E197B0`）唯一调用点是平台初始化 `0x41E01CDC`，只解析 **boot 分区** 的 cmdline
（`0x45000000+0x40`）。所以 `fastboot boot` 一个 arm64 `boot.img` 时标志仍是 boot 分区
留下的 0（原厂 `32N2`）→ 走 32 位路径 → 失败。这就是 `fastboot boot` 引导 arm64 的根因。

**要 patch 原机 LK 的话**（仅 `fastboot boot` 需要）：在 `cmd_boot` 里、`0x41E1BD6A` 调
`boot_linux_fdt` 之前，用下载 header 的 cmdline（`r4+0x40`，第三段 `cmdline[0x12..0x13]`）
判断 `"64"` 并把标志 `0x41E581B0` 置 1/0；因为原指令区没有空洞，需要找一处代码洞放
Thumb 小桩并改一条 `bl`。`fastboot flash boot` 走 boot 分区 cmdline，**不需要 patch**。

## 原机 LK 二进制补丁（`lk-patch` 工作流，2026-12-18）

路线：**不重建 LK，直接 patch 原机 `android/lk.img`**（仓库内保存一份输入副本
`artifacts/lk/lk-stock.img`，sha256 `e88f786b936743a1b9c0704b102b061b561c396d339a15cc52793d5024727877`）。

- 脚本：`lk/patch_stock_lk.py`
- 工作流：`.github/workflows/lk-patch.yml`（push 到 `lk/patch_stock_lk.py` / `artifacts/lk/**` /
  该工作流文件时自动跑，也可 `workflow_dispatch`）
- 产物（artifact `lk-patched`）：`lk-patched.img`（512 KiB，MTK 头不变）、`.sha256`、`.report.txt`

补丁只改 2 处（body 偏移）：

| 位置 | 原内容 | 改成 |
| --- | --- | --- |
| `0x1BAD6`（`cmd_boot` 里，`0x41E1BAD6`） | `mov.w r0,#0x260`（`4ff41870`） | `bl 0x41E3FBCE`（`24f07af8`） |
| `0x3FBCE`（rodata 零填充区 `0x3FBCD..0x3FC0C` 共 63 字节，无引用） | 全零 | 38 字节 Thumb 桩（见下） |

桩（`0x41E3FBCE`）：

```
ldrb.w r0,[r6,#0x52]   ; r6 = fastboot 下载的 boot_img_hdr；cmdline 在 +0x40
cmp    r0,#'6'         ; cmdline[0x12] == '6' ?
bne    not64
ldrb.w r0,[r6,#0x53]   ; cmdline[0x13] == '4' ?
cmp    r0,#'4'
bne    not64
movs   r0,#1
b      store
not64: movs r0,#0
store: ldr r3,[pc,#8]  ; = 0x41E581B0（64 位标志）
str    r0,[r3]
movw   r0,#0x260       ; 还原被替换的指令
bx     lr
```

行为：`fastboot boot` 的 boot.img cmdline 第三段是 `64` → 标志=1（arm64 路径，内核拷到
`0x45000000` 再解压）；否则标志=0（32 位路径，和原机一致，Magisk 的 32 位 boot.img 仍可
`fastboot boot`）。`fastboot flash boot` 走 boot 分区 cmdline，本来就不需要这个补丁。

CI 校验（run `50208182139` 成功）：输入 sha256 必须是原机镜像；hook 原字节必须是
`4ff41870`；桩区必须全零；capstone 反汇编断言 `hook = bl 0x41E3FBCE`、桩字面量
`= 0x41E581B0`；产物只允许 hook+桩两处变化、MTK 头与大小不变。
产物 sha256：`0bbdfe8bb220936943e1e7eaf8da139d2e851bfaf6acf124f4c46a657ee184c6`。

刷写与回滚：

```
fastboot flash lk lk-patched.img      # 刷补丁版（只在 fastboot 可用时）
fastboot reboot
# 回滚：
fastboot flash lk artifacts/lk/lk-stock.img   # 原机 lk.img
# 若 fastboot 不可用：SP Flash Tool 深刷原机 lk.img（preloader 未动）
```

注意：这是**改原机 LK**，刷错会导致无法进 fastboot（需 SP Flash Tool 深刷恢复）；
`fastboot flash boot` 那条路不需要本补丁，可先用它验证 K64。

### 两个 LK 产物对比（2026-12-18）

| 产物 | 生成方式 | 大小 | sha256 | 风险 |
| --- | --- | --- | --- | --- |
| `lk-community-dualmode.bin` | `lk.yml` 重建（run `50209801913`，`dual_mode=true`，v168-ci `7984fe6`） | 327,680 B | `8a618d046125afa764f7a66388cf2f13083f74c75545f60a1e95d61295a603fc` | 重建版此前实机刷入反复重启、无 logo（板级差异），只作对比 |
| `lk-patched-stock.img` | `lk-patch` 工作流（run `50208182139`，v168-ci `ca50e82`） | 524,288 B | `0bbdfe8bb220936943e1e7eaf8da139d2e851bfaf6acf124f4c46a657ee184c6` | 只改原机 LK 两处（`cmd_boot` hook + rodata 桩），推荐 |

两份都在工作区 `lk_out/`（`lk_out/README.md` 有刷写/回滚命令）。

## 实机结果（2026-12-18，原机 patch LK）

- `lk-patched-stock.img`（run `50208182139`）：**能正常引导原机 Android** → 补丁安全，32 位路径没被破坏。
- `fastboot boot boot.img`（我们的 arm64 boot.img）：直接进了 Android（需要 fastboot 主机端输出才能判断是 LK 报错
  还是跳转后挂住被 WDT 复位）。
- `fastboot flash boot boot.img`：**卡 logo 约 10~15 s 后重启**，与 WDT 超时（DTS `timeout-sec = <10>`）一致；
  可能是 LK 的 K64 路径挂住，或内核在 `mtk_wdt` probe 前就卡住。
- 下一步：内核已把 WDT 关闭提前到 `early_initcall`（kernel `465dd033b`，run `50315283579`，`kernel_out/boot.img`），
  刷入后看「是否还重启」；有串口（921600 8N1）就能直接看 `[LK]jump to K64` / `decompress kernel image fail!!!` /
  内核 earlycon，详见 `docs/4-watchdog.md` 末节。

## LK 侧颜色标记（marker 模式，2026-12-19）

内核侧颜色标记在实机上没变色（logo → 20 s → 黑屏重启），说明内核很可能没跑到 `setup_arch`
（或者 framebuffer 地址不对）。为了定位 LK 卡在哪，`lk/patch_stock_lk.py` 增加 `--mode marker`：

| 点 | 原指令 | 改成 | 颜色 |
| --- | --- | --- | --- |
| `0x41E19E74`（flag≠0 进入 64 位路径时，原 `bl 0x41e03eb4` 返回 `r0=0x45000000`） | `bl 0x41e03eb4` | `bl site_A`：填橙（字节 `0xE0` 重复）+ 返回 `r0=0x45000000` | **橙色** |
| `0x41E1A120`（打印 `lk finished --> jump to linux kernel` 处，即将跳转） | `bl 0x41e1e744`（dprintf） | `bl site_B`：填蓝（字节 `0x1F` 重复） | **蓝色** |

桩在 `0x41E3FBCE`（56 字节，同一块 rodata 零填充区）：先填 8 MiB framebuffer（`0x7F000000`），
再按点设色。`0x41E1A120` 在 32 位和 64 位路径都会经过，所以**用 marker 版 LK 引导原机 Android
时应能看到一闪蓝色**——这同时验证了 framebuffer 地址 `0x7F000000` 是对的。

产物：`lk-marker.img`，sha256 `329386eb5c0f15fde23c41910e68c64547e57ff0e4c75e5b6513548528a9bf8a`
（CI run `50471500331`，工作区 `lk_out/lk-marker-stock.img`）。flag 模式与 marker 模式互斥
（共用同一块 63 字节零填充区），marker 版不含 fastboot-boot 标志补丁。

判读：刷 `lk-marker-stock.img` + `kernel_out/boot.img`（内核颜色标记版）后看屏幕最终颜色：
- **一直是原机 logo** → LK 没到 `0x41E19E74`（还没进 64 位路径就挂了，或 fb 地址不对；用原机 Android 验证蓝闪可排除后者）；
- **橙色** → 进了 64 位路径（`64N2` 生效），但没到 `0x41E1A120` → 卡在解压或 dtb 检查；
- **蓝色** → 解压 + dtb 检查都过、即将跳转 → 卡在 SMC/ATF 或内核最早期；
- **白/红/绿/蓝/黄**（内核侧颜色）→ 内核已启动，按 `docs/3-64bit-chain.md` 的颜色表判读。

## 实机第二轮（2026-12-19）：颜色仍无变化 + 两个新发现

- 内核颜色标记版（`c79ff4f95`）与 LK marker 版（`329386eb…`）实机都没看到颜色变化，约 15 s 重启。
- **内核头**（回答「有没有加 Android 特殊头」）：
  - `Image` 用的是标准 arm64 Image 头：`code0`=EFI NOP、`code1`=`b primary_entry`、
    `text_offset=0`、`image_size=25821184`、`flags=0xa`、`0x38` 处 magic `ARM\x64`、PE 头偏移 64；
    没有额外「Android 特殊头」，LK 的 K64 路径也不解析内核头——解压 `Image.gz` 到 `0x40080000` 后直接跳。
  - `boot.img` 用原机 Android boot image 模板（`ANDROID!`、header_version 0、page 2048、
    kernel 0x40080000 / ramdisk 0x44000000 / tags 0x4e000000、cmdline `bootopt=64S3,32N2,64N2 …`），
    已用黄金回环 + AOSP mkbootimg 交叉校验（`bootimg-check` run `50336932950`）。
- **K64 路径的 dtb 检查**：解压成功后 LK 在 `0x41E19992` 读 `r4`（= `tags_addr` 0x4E000000）处的
  0xd00dfeed magic；即 64 位路径要求 dtb 已经在 `tags_addr`。
- **platform init 的 ASSERT 死循环**（新发现，可能解释「完全没颜色」）：
  `0x41E01DB6` 调 `0x41E1663C`，返回值非 0 就走 `0x41E01DBE` 打印 `<ASSERT> platform/mt6735/platform.c`
  然后 `b .`（`0x41E01DCE`）死循环 → 15~20 s 后 WDT 复位。它在 **boot 命令之前**，
  所以 `0x41E19E74`/`0x41E1A120` 的 LK 颜色标记根本不会执行。
- 下一步验证 framebuffer 地址：用 `lk-marker-stock.img` 引导**原机 Android** `boot.img`，
  `0x41E1A120` 在 32/64 位路径都会经过，应看到**一闪蓝色**再进 Android；看到蓝闪 = `0x7F000000` 正确，
  否则要另找 LK 真正的 fb 地址。

## 第三轮（2026-12-19）：framebuffer 通道不可用 → 改用「时间信号」探针（reset 模式）

实机：用 `lk-marker-stock.img`（含 `0x41E1A120` 蓝标记）引导**原机 Android** 也**没有蓝闪**。
`0x41E1A120` 在 32/64 位路径都会经过（原机 Android 必然走到），所以结论是：
**写物理 `0x7F000000` 这块内存屏幕不会有反应**（fb 地址不对，或屏是带 GRAM 的 cmd 模式面板，LK 推完帧就不再刷新）。
→ 之前「内核/LK 颜色没变 = 没走到」的推论作废；颜色这条通道先放下。

新通道 `--mode reset`（`lk/patch_stock_lk.py`）：在指定 4 字节 `bl` 处插桩，桩里
写 `WDT_SWRST`（`0x10007014 = 0x1209`）触发**立即复位**，再写 `WDT_MODE = 0x22000014`
（KEY + 关 EN）并 `b .`。效果：**该点被走到 → 立刻重启（~1-2 s）；没走到 → 仍 ~15 s 后复位**。
不依赖屏幕，只看重启时间。

| 镜像 | 插桩点 | 含义 | sha256 |
| --- | --- | --- | --- |
| `lk-reset-init.img` | `0x41E01DB6` | platform init 的 ASSERT 检查前（`bl 0x41e1663c`） | `4b20c848…aff7` |
| `lk-reset-k64.img` | `0x41E19E74` | 进入 64 位路径（`bl 0x41e03eb4`） | `ce2764df…7aa4` |
| `lk-reset-jump.img` | `0x41E1A120` | 即将跳转（`bl dprintf 'lk finished'`） | `ada43948…4065` |

CI run `50473696271` 成功，产物在工作区 `lk_out/`。

判读顺序（每次刷一个探针 + 观察重启时间）：
1. 先验证信号：`lk-reset-jump.img` + **原机** `android/boot.img` → 应**立刻重启**（不进 Android）→ 信号可用；
2. `lk-reset-jump.img` + `kernel_out/boot.img` → 立刻重启 = LK 走到「即将跳转」→ 问题在 SMC/ATF/内核最早期；
   仍 15 s → 换 `lk-reset-k64.img`；
3. `lk-reset-k64.img` → 立刻重启 = 进了 64 位路径（卡在解压或 dtb 检查）；仍 15 s → 换 `lk-reset-init.img`；
4. `lk-reset-init.img` → 立刻重启 = 走到 platform init 的 ASSERT 检查；仍 15 s = 卡在它之前。

## 第四轮（2026-12-19）：reset 探针实机结果

| 测试 | LK | boot.img | 现象 | 结论 |
| --- | --- | --- | --- | --- |
| 1 | `lk-reset-jump.img`(0x41E1A120) | 原机 `android/boot.img` | logo → ~20 s 重启，不进 Android | 探针生效（**时间信号可用**）；logo 到「即将跳转」约 20 s |
| 2 | `lk-reset-jump.img`(0x41E1A120) | 我们的 `kernel_out/boot.img` | logo → ~20 s 重启 | 同点被走到 → **LK 完成了整个 boot 流程，到了即将跳转** |
| 3 | `lk-reset-k64.img`(0x41E19E74) | 我们的 | logo → ~20 s 重启 | 进入 64 位路径的点也走到 |
| 4 | `lk-reset-init.img`(0x41E01DB6) | 我们的 | **不亮 logo**，USB 连接提示音一声，~26 s 重启，全黑 | platform init 的 ASSERT 检查点被走到，且它在**显示初始化之前**（所以没 logo） |

顺带核实 `0x41E1A120` 确实两条路径共用：`0x41E1A10A-0x41E1A110` flag≠0 → `0x41E1A4D0`
（设 r1="64Bit"）→ 跳回 `0x41E1A11A` → `0x41E1A120` dprintf → `0x41E1A12E` → `bl 0x41E1992C` (lk_jump64)；
flag=0 直接落到 `0x41E1A114`（"32Bit"）→ 同一个 `0x41E1A120`。

**结论**：用我们的 `boot.img` 时 LK 一路走到「即将跳转」（`0x41E1A120`）并执行了
`smc 0x82000200`（`0x41E1A136` → `0x41E1992C` → `0x41E1841C`）。所以卡点在**跳转之后**：
ATF 的 smc 处理，或内核最早期（`primary_entry` 之前/之中）。

下一步（kernel `988845b8d`，CI run `50477368796`）：在 `primary_entry` **第一条指令**关 WDT
（MMU 未开，直写物理 `0x10007000` 的 `WDT_MODE=0x22000014`）：
- 内核真的开始执行 → WDT 被关 → 设备**不再 ~20 s 自动复位**（一直挂着，需手动重启）；
- 内核根本没执行 → 仍 ~20 s 被 WDT 复位。

## 第五轮（2026-12-19）：内核侧「到底有没有开始执行」探针

kernel `da73e59cd`（CI run `50477908765` 成功，`boot.img` sha256 `9764ad0c…6020`）在
`arch/arm64/kernel/head.S` 的 `primary_entry` **第一条指令**关 WDT（MMU 未开，直写物理）：

```
0x413d1068  mov  x9, #0x7000
0x413d106c  movk x9, #0x1000, lsl #16      ; x9 = 0x10007000 (TOPRGU)
0x413d1070  mov  w10, #0x22000000
0x413d1074  movk w10, #0x14                ; w10 = 0x22000014 (KEY | EXRST_EN | AUTO_START, EN=0)
0x413d1078  str  w10, [x9]                 ; WDT_MODE
0x413d107c  bl   record_mmu_state          ; 原来的第一条
```

判读（刷 `kernel_out/boot.img`，LK 用原机或 `lk-patched-stock.img` 都行）：
- **设备不再 ~20 s 自动重启**（一直黑屏挂着，要手动重启）→ 内核**真的开始执行**了 → 卡点在内核早期；
- **仍 ~20 s 复位** → 内核根本没执行 → 卡在 `smc 0x82000200`（ATF 那一侧）。

## 原机 Android 的 /proc/cmdline（2026-12-19，用户提供）

```
console=tty0 console=ttyMT0,921600n1 root=/dev/ram vmalloc=496M androidboot.hardware=mt6735
slub_max_order=0 slub_debug=O bootopt=64S3,32N2,32N2 lcm=1-nt35521_dsi_6735_H fps=5934
vram=13172736 printk.disable_uart=1 bootprof.pl_t=4133 bootprof.lk_t=2432 boot_reason=4
androidboot.serialno=… androidboot.bootreason=wdt_by_pass_pwk gpt=1
```

要点：
- `bootopt=64S3,32N2,32N2`：**第三段是 `32N2`** → 原机 LK 把 64 位标志置 0（32 位启动）。
  我们的 `boot.img` 是 `bootopt=64S3,32N2,64N2` → 第三段 `64N2` → 标志置 1（64 位路径）——和反汇编的
  `platform_parse_bootopt`（读 cmdline+0x12 前两字节 `64`/`32`）一致。
- `androidboot.bootreason=wdt_by_pass_pwk` + `boot_reason=4`：**上一次复位是 WDT 复位** →
  ~20 s 自动重启确实是看门狗干的，关 WDT 的探针思路成立。
- `lcm=1-nt35521_dsi_6735_H`：屏是 NT35521 DSI（带 GRAM 的 cmd 模式，推完帧不再刷新 →
  写 fb 内存屏幕不动的原因）。
- `vram=13172736`（0xC90000）：帧缓冲 12.56 MiB，起点仍是 DT 的 0x7F000000。
- `console=ttyMT0,921600n1` + `printk.disable_uart=1`：原机串口是 MTK 的 ttyMT0，本机无串口引出。
- `bootprof.pl_t=4133 bootprof.lk_t=2432`：原机 preloader 4.1 s、LK 2.4 s。
  → 说明「走到 `0x41E1A120` 立刻复位」的 SWRST 探针若真生效，重启应该发生在 logo 后 ~2 s，
  而不是 ~20 s；所以**「SWRST 立即复位」那版探针的时间信号不可靠**（20 s 更像 WDT 超时）。

## 第六轮（2026-12-19）：reset 探针改成「关 WDT + b . 挂住」

因为时间信号不可靠，`--mode reset` 的桩改成：**关 WDT（`WDT_MODE=0x22000014`）后 `b .`**，
判读不依赖时间：

- **走到插桩点** → WDT 被关、死循环 → 设备**不再自动重启**（一直黑屏挂着，要手动重启）；
- **没走到** → WDT 仍在 → 仍 ~20 s 自动复位。

CI run `50479284736` 成功，工作区 `lk_out/` 已更新：

| 镜像 | 插桩点 | sha256 |
| --- | --- | --- |
| `lk-reset-init.img` | `0x41E01DB6`（platform init ASSERT 检查前） | `57dad808…95ad` |
| `lk-reset-k64.img` | `0x41E19E74`（进入 64 位路径） | `d696be8b…5da9` |
| `lk-reset-jump.img` | `0x41E1A120`（即将跳转） | `c58fa34f…5bf6` |

## 第七轮（2026-12-19）：内核探针仍 20 s 重启 + 第三方确认原机 LK 能引导 64 位

- 实机：刷 `kernel_out/boot.img`（kernel `da73e59cd`，`primary_entry` 第一条指令关 WDT）后**依旧 logo → ~20 s 重启**。
  → 内核的第一条指令没有起作用（要么内核根本没被跳进来，要么 ATF 是带着 MMU/页表进入内核、
  写物理 `0x10007000` 触发异常，内核在第 5 条指令就挂了）。
- 用户转述**第三方消息：原机 LK 可以引导 64 位系统（已经有人进入系统）**。
  → LK 的 K64 路径 + `smc 0x82000200` + ATF 这条路是通的，问题在**我们的镜像/入口侧**
  （boot.img 参数、cmdline、dtb、内核镜像本身，或入口时的 CPU 状态）。

下一步（按优先级）：
1. 向第三方要一份能启动的 64 位 `boot.img`（或至少：kernel_addr、cmdline、内核版本/类型、
   是 `fastboot boot` 还是 `flash boot`），和我们的逐项对比；
2. 用**挂住探针** `lk-reset-jump.img`（`0x41E1A120`，关 WDT + `b .`）+ 我们的 boot.img 复测：
   设备不再自动重启 = LK 确实走到跳转点（不依赖时间）；仍 20 s = 没走到；
3. 换一个不依赖设备寄存器写的内核探针（例如只在 `primary_entry` 里 `b .`，或在
   `setup_arch` 之后再用 `of_iomap` 关 WDT）来排除「ATF 带 MMU 进入导致写 0x10007000 异常」。

## 第八轮（2026-12-19）：第三方方案到手 —— 不改 LK，用 zimage64 shim

用户转来第三方（v168-linux-port，已进入 64 位系统）的文档 `docs/7-不改LK启动Linux移植指南.md`。
要点（**修正我们前面的几处判断**）：

1. **原厂 LK 永远按 32 位协议跳进 `kernel_addr`**：LK 自己合成 cmdline 并注入
   `bootopt=64S3,32N2,32N2`，**改 boot.img 头里的 cmdline 无效**（对方 k85/k86 实测）。
   → 我们前面「boot.img cmdline 第三段写 64N2 让 LK 走 K64 路径」不成立；我们的 arm64
   `Image` 在 `0x40080000` 被当 32 位代码执行 → 跑飞 → WDT 复位，这解释了「logo → 20 s 重启」。
2. **可行路线**：kernel 段放 **zimage64 shim** 的 boot.img（`fastboot boot` 或 flash boot 都行）。
   shim 是 32 位入口（`_start` 链接在 `0x40200000`），用 `smc 0x82000200`（r4=1）切 AArch64，
   再用 DTB 的 cmdline、arm 120 s 看门狗、开 MMU 解压 64 位 Image、关 MMU/清 cache、跳 AArch64 内核。
3. **`kernel_addr` 必须 = shim 入口 `0x40200000`**（不是 0x40080000）；ramdisk `0x44000000`、
   tags `0x4e000000`、page 2048 不变。
4. **cmdline 走 DTB**：`/chosen/zimage64,cmdline-override`（shim 改名成 bootargs）；
   **initramfs 地址走 DTB**：`/chosen/linux,initrd-start/end`（LK 不告诉内核 ramdisk 地址）。
5. **看门狗基址是 `0x10212000`**（TOPRGU），不是我们探针里写的 `0x10007000` → 我们之前的
   「关 WDT / SWRST」探针全打在空地址上，所以既没关掉 WDT 也没立即复位（20 s 复位一直是 WDT）。
   内核 `mtk_wdt` 用的是 DT 节点（`0x10212000`，正确），但 head.S 探针和 LK 探针写错了地址。
6. **LK 的帧缓冲在 `0xbf330000`（行距 2944）**，不是我们填的 `0x7F000000` → 颜色标记写错了地方。
7. 对方安全红线：只用 `fastboot boot`，不 `fastboot flash`；`fastboot boot` 路径 LK 不 arm 看门狗，
   由 shim 自己 arm 120 s。

已落地到本仓库：
- `v168-ci/zimage64/`：上游 zimage64（GPL-2.0）+ uzlib/udt + 我们的 `main.c` 改动
  （`dtb_off` 用自带 DTB、`wdt_arm(120)`@`0x10212000`、两段 `disable_mmu` 清 cache）+ `README-V168.md`；
- `v168-ci/.github/workflows/shim.yml`：编 Image + dtbs → `fdtput` 补 `/chosen` 三属性 →
  `mkzimage64` 出 `kernel.shim` → `tools/bootimg.py` 以 `kernel_addr=0x40200000` 打 boot.img。

### shim 构建结果（CI run `50481943600`）

- kernel `404cd0715`（已 `git revert` 掉 4 个调试探针提交：颜色标记 + head.S 关 WDT 探针——
  它们写的 `0x7F000000`/`0x10007000` 都是错的地址，留着有风险）；
- shim：入口 `0x40200000`（`.text` 0xdff8）、`dtb_off=0x9858f0`、`compressed=0x9778ea`、
  `uncompressed=0x18a0000`、magic `0x644d5241`；
- DTB `/chosen` 已补 `zimage64,cmdline-override`（`console=tty0 ignore_loglevel loglevel=8
  clk_ignore_unused pd_ignore_unused regulator_ignore_unused iommu.passthrough=1
  mtk_wdt.nowayout=1 panic=10 AUTO_REBOOT=1800`）与 `linux,initrd-start/end`
  （`0x44000000` .. `0x44000000 + 2349965`）；
- `boot.img` 12,351,488 B sha256 `e310d6bd…1757`（kernel_addr `0x40200000`，kernel 段 = shim 载荷，
  bootopt `64S3,32N2,32N2`）；工作区 `shim_out/`（boot.img / kernel.shim / v168.dtb / Image /
  initramfs.cpio.gz / build-info.txt / SHA256SUMS）。
- 用法：`fastboot boot shim_out/boot.img`（或 `fastboot flash boot shim_out/boot.img`），**原机 LK 即可**。
