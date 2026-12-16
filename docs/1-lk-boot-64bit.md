# 1 · LK 能否引导 64 位内核

- 探查对象：V168（MediaTek MT6737T / Android 6 / 32 位）原机引导链
- 探查日期：2026-12-16
- 结论：**能**。条件是 boot 镜像按 64 位布局打包（内核加载地址 `0x40080000`）并在 cmdline 写 `bootopt=64S3,32N2,64N2`；32 位 LK 自己不能执行 AArch64 指令，真正的模式切换由 ATF（本机 `tee1.img`，AArch64 BL31）通过 SMC 完成。
- 实机验证：**未做**（状态：证据级）。若实机的 LK 是社区所说“broken bootloader”，则退回 bootshim 方案（见第 5 节）。

## 1. 引导链与本机镜像证据

本机备份在 `android/`：`lk.img`（引导器）、`tee1/tee2.img`（ATF/TEE）、`boot.img`（Android boot image v0）。

| 镜像 | 关键信息 | 说明 |
| --- | --- | --- |
| `boot.img` | cmdline `bootopt=64S3,32N2,32N2`；kernel_addr `0x40008000`；ramdisk_addr `0x44000000`；tags_addr `0x4e000000`；页大小 2048 | 当前是 32 位内核布局（第三段 `32N2`） |
| `lk.img` | 含字符串 `bootopt=`、`Warning! No bootopt info!`、`64 bit kernel can't boot at g_boot_hdr->kernel_addr=0x%08x`、`[LK]jump to K64 0x%x`、`smc jump`、`Do nothing now! wait for SMC done`；平台代码路径 `platform/mt6735/platform.c` | LK 编入了 K64 分支，且平台是 mt6735 系（MT6737T 同族） |
| `tee1/tee2.img` | ATF `v1.0(debug)`，`Built : 18:58:10, Sep 11 2017`；符号 `bl31_plat_get_next_kernel64_ep_info`、`el3_exit`、`MTK_SIP_KERNEL_WDT`；代码路径 `lib/aarch64/xlat_tables.c`、`lib/cpus/aarch64/cpu_helpers.S` | ATF 是 **AArch64** 构建，具备“下一个 64 位内核入口”的处理能力 |

三者合起来说明：本机引导链 = 32 位 preloader/LK → SMC → AArch64 BL31（EL3）→ 按 bootopt 决定以 AArch32 或 AArch64 进入内核。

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
| [LineageOS-MediaTek/android_device_unihertz_jellypro](https://github.com/LineageOS-MediaTek/android_device_unihertz_jellypro) `BoardConfig.mk` | 同平台设备 **MT6737T**（Unihertz Jelly Pro）：`TARGET_ARCH := arm64`、`TARGET_KERNEL_ARCH := arm64`、`BOARD_KERNEL_BASE := 0x40000000`、`BOARD_KERNEL_OFFSET := 0x00080000`、cmdline `bootopt=64S3,32N2,64N2` — 同类设备已用这套参数跑 64 位内核 |
| [MediaTek-Labs/common-kernel-4.19](https://github.com/MediaTek-Labs/common-kernel-4.19) `build-howto.txt` | 官方打包命令：`--cmdline "bootopt=64S3,32N2,64N2" --base 0x40000000 --kernel_offset 0x00080000` |
| [mt6735-mainline/BOOTSHIM](https://github.com/external-mirrors/mt6735-mainline-bootshim)（GitLab `mt6735-mainline` 的镜像） | 解释 bootopt 三段语义与 SMC 换 AArch64 的机制；并指出**部分 MT6737T 设备的 stock bootloader 是 broken 的**（如 Samsung Galaxy Grand Prime+），改第三段无效、内核始终 AArch32，需要 bootshim |

社区同族项目 [mt6735-mainline](https://github.com/external-mirrors/mt6735-mainline-linux)（GitLab `mt6735-mainline`）维护着 MT6735 的 arm64 主线内核（分支 `mt6735-stable-6.19.y`、`mt6735-stable-7.0.y`、`mt6735-staging`）、U-Boot 与 pmaports，可直接借鉴设备树与驱动适配。

## 4. 本机现状与目标参数的差异

| 参数 | 现状（32 位） | 64 位目标 |
| --- | --- | --- |
| `bootopt` 第三段 | `32N2` | `64N2` |
| kernel_addr | `0x40008000`（kernel_offset `0x8000`） | `0x40080000`（kernel_offset `0x80000`，512 KiB 对齐） |
| 内核格式 | arm32 zImage | arm64 `Image.gz` + dtb（`Image.gz-dtb`） |
| 设备树 | 3.18 厂商 dtb | 主线 arm64 dts（需自建 mt6737 dtsi，见第 6 节风险） |
| 其余 boot.img 字段 | base `0x40000000`、ramdisk `0x44000000`、tags `0x4e000000`、页 2048 | 保持不变 |

## 5. 实施路径

**路径 A：直接改 boot.img 走 64 位（先试，成本最低）**

```bash
mkbootimg --base 0x40000000 \
          --kernel_offset 0x00080000 \
          --ramdisk_offset 0x04000000 \
          --tags_offset 0x0e000000 \
          --pagesize 2048 \
          --kernel Image.gz-dtb \
          --ramdisk ramdisk.img \
          --cmdline "bootopt=64S3,32N2,64N2 <原有 cmdline 其余部分>"
```

验证方式：`fastboot boot boot64.img`（不刷写、失败可断电回滚）；有串口则直接看 LK 与内核日志。若 LK 的 fastboot 不支持 `boot` 命令，则退回“刷 boot 分区”的方式，保留 `android/boot.img` 作回滚镜像。若 LK 打印 `[LK]jump to K64 0x40080000` 即证明本机 LK 支持；若没有任何输出或直接重启，则怀疑是 broken LK。

**路径 B：bootshim（路径 A 失败的兜底）**

社区 bootshim 是一小段 AArch32 代码，放在 boot.img 的 kernel 位置，自己发 `MTK_SIP_KERNEL_BOOT_AARCH32` SMC，让 CPU 切到 AArch64 后跳到附加在后面的程序（arm64 kernel 或 U-Boot）。要点：

- 参考实现 [bootshim](https://github.com/external-mirrors/mt6735-mainline-bootshim)：`main.S` 发 SMC；`SConstruct` 里 `aarch32_base = 0x40004000`、`aarch64_base = 0x40008000`（**要按 V168 的 boot.img 布局改**，本机 kernel_addr 是 `0x40008000`）。
- 触发条件：路径 A 证明 LK 忽略第三段（broken）时才用。
- 后续若 kernel 镜像超过 boot 分区容量，再在 shim 后接 U-Boot（mt6735-mainline 的做法）。

**路径 C：32 位主线（保底，不改 bootloader）**

保持 `bootopt=...,32N2` 与 `kernel_addr=0x40008000`，编译 armv7 内核。代价：失去社区 MT6735/MT6737 的 arm64 设备树与驱动可直接复用性（主线 arm 侧只有 `clk-mt6735-*` 等零星支持），几乎所有驱动要从零适配。

> 建议：P1 先用路径 A 探一次（成本是一次 mkbootimg + `fastboot boot`），LK 通过则全线走 arm64，与 `mt6735-mainline` 保持同路线；不通过再评估路径 B。

## 6. 风险与待验证

- **本机 LK 是否真的响应第三段**：二进制含 K64 字符串，但是否为社区所说 broken 版本只能实机确认（`fastboot boot` 安全）。
- **ATF 的 SMC 处理路径**：`tee1.img` 有 `bl31_plat_get_next_kernel64_ep_info` 与 AArch64 代码，但未反汇编确认 `0x82000200` 的完整处理；可在验证时用 LK 串口日志佐证。
- **主线设备树**：主线（`torvalds/linux`）当前**没有** mt6737 / mt6735 的 dts（`arch/arm*/boot/dts/mediatek` 均无），需自建 dtsi 或基于 `mt6735-mainline` 的树移植；社区树已有 mt6735，mt6737 需补差异。
- **64 位下的固件生态**：本机 Android 6 是 32 位用户态，TEE/VPL/modem 固件在 64 位内核下是否正常未知；DRM/LCM/充电等驱动适配量不小。
- **回滚**：只动 `boot` 分区、不动 `lk`/`tee`；`fastboot boot` 不写分区，刷入前保留 `android/boot.img`。

## 7. 参考链接

- LK 源码镜像（MT6737）：<https://github.com/SoCXin/MT6737>
- LK 源码镜像（MT6735）：<https://github.com/lanlanpy/mt6735_bootloader>
- 同平台 MT6737T 设备 arm64 配置：<https://github.com/LineageOS-MediaTek/android_device_unihertz_jellypro>
- MediaTek 官方内核打包说明：<https://github.com/MediaTek-Labs/common-kernel-4.19>
- MT6735 mainline 社区（内核 / U-Boot / bootshim / pmaports 镜像）：<https://github.com/external-mirrors/mt6735-mainline-linux>、<https://github.com/external-mirrors/mt6735-mainline-u-boot>、<https://github.com/external-mirrors/mt6735-mainline-bootshim>
