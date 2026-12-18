# 3 · 64 位启动链路（当前方案）

- 日期：2026-12-16
- 状态：**内核侧与 LK 侧产物均已由 CI 实跑验证**（kernel run 49727866659、lk run 49732477873），实机验证未开始
- 相关：[1-lk-boot-64bit.md](1-lk-boot-64bit.md)（LK 实测与机制）、[2-bootimg-analysis.md](2-bootimg-analysis.md)（原机 boot.img）、`lk/README.md`、`initfs/README.md`

## 1. 链路总览

```
preloader（stock，未动）
   └─ lk_64.bin（重建的 LK，AArch32；本补丁让它解析 bootopt 第三段并在 kernel_addr 未对齐时重定位）
        └─ SMC 0x82000200（MTK_SIP_KERNEL_BOOT_AARCH32）→ ATF BL31（AArch64，stock，未动）
             └─ arm64 Linux（入口 0x40080000，EL2；Image.gz + 追加 dtb）
                  └─ initramfs（rescue initfs：busybox + parted + USB CDC-ACM 串口 + reboot）
```

关键改动只有两处：**boot.img 按 64 位布局重新打包**、**LK 换成打过补丁的 lk_64.bin**；preloader 与 ATF/TEE 一律不动（刷坏风险最高）。

## 2. 产物与来源

| 产物 | 产出工作流 | 内容 / 参数 | 刷写目标 |
| --- | --- | --- | --- |
| `Image.gz` | `.github/workflows/kernel.yml` | 7.3.9 arm64 + `v168_defconfig` + `v168.dts`（dtb 单独出，打包时追加） | — |
| `initramfs.cpio.gz` | 同上 | Alpine 静态 busybox + parted（sha256 钉死）、USB CDC-ACM、reboot/poweroff | — |
| `boot.img` | 同上 | `Image.gz-dtb` + initramfs；`kernel_addr=0x40080000`、`ramdisk=0x44000000`、`tags=0x4e000000`、page 2048、cmdline `bootopt=64S3,32N2,64N2` | `boot` |
| `lk_64.bin` | `.github/workflows/lk.yml` | 基于 SoCXin/MT6737 LK（pin commit）打 5 个补丁后重建，MTK 512 B 头，实测 **327,344 B**（sha256 `08534036…d995`） | `lk` |

CI 产物名：`v168-kernel`（含 Image.gz / v168.dtb / initramfs.cpio.gz / boot.img / SHA256SUMS / build-info.txt）、`lk_64.bin`（含 sha256、build-info、build.log）。

LK 首次成功结果（v168-ci run `49732477873`，commit `71506ca`）：`lk_64.bin` 327,344 B，头部 magic `0x58881688`（与原机一致），二进制含 `[LK]jump to K64`、`[V168] bootopt kernel field` 标记，不再含 `64 bit kernel can't boot`；5 个补丁见 `lk/patches/`。

首版内核构建（v168-ci run `49737570085`，commit `74f8764`，ccache 精确命中、构建 45 s）：`boot.img` cmdline = `bootopt=64S3,32N2,64N2 console=ttyS0,921600n8 earlycon`，`Image.gz` 13,652,049 B、`v168.dtb` 9,800 B、`initramfs.cpio.gz` 1,815,751 B、`boot.img` 15,480,832 B。

内核首次实跑结果（v168-ci run `49727866659`，commit `fcd77fa`）：构建成功，`Image.gz` 13,651,929 B、`v168.dtb` 9,800 B、`Image.gz-dtb` 13,661,729 B、`initramfs.cpio.gz` 1,815,751 B、`boot.img` 15,480,832 B（boot 分区 16 MiB 内，余量仅约 1.2 MB）。下载 artifact 复核：boot.img 头 `kernel_addr=0x40080000`、`bootopt=64S3,32N2,64N2`、追加 dtb 9,800 B；initramfs 167 条目含 `/init`、`busybox`、`parted`、musl 加载器。

## 3. LK 补丁要解决的问题（为什么原先"64 位不可用"）

1. `platform_parse_bootopt()` 用固定偏移 `0x12` 取第三段，bootopt 段长度变化时静默失效 → 改为按逗号解析。
2. `boot_linux_fdt()` 在 64 位路径要求 `kernel_addr & 0x7FFFF == 0`，否则打印 `64 bit kernel can't boot ...` 并 `while(1)` —— 原机 `boot.img` 是 `0x40008000`（32 位布局），所以"只改 bootopt"必然挂死，表现就像 LK 不支持 64 位 → 补丁改为把解压/入口地址上移到 `0x40080000` 并继续。
3. 可选 `V168_FORCE_K64=1` 构建开关（boot.img cmdline 改不动时的 bring-up 手段）。

> 这三点说明：此前"LK 不响应第三段"的实机结论很可能是上述对齐 trap 造成的假阴性——`lk_64.bin` 正好验证这个假设。

## 3.5 arm64 Image 体积与 LK 的 K64 解压窗口（2026-12-17 实测）

下载内核 artifact 解压后实测：**`Image` = 35,326,464 B（33.7 MiB）**，而原机 LK 的
K64 路径是「把 `Image.gz` 解压到 `g_boot_hdr->kernel_addr`」：

- 内核加载地址 `0x40080000`，LK 自己链接在 `0x41E00000` → 物理空隙只有
  `0x41E00000 - 0x40080000 = 0x1D80000`（29.5 MiB）；
- LK 源码里 `decompress_kernel(..., 0x1C00000)` 的解压输出上限是 **28 MiB**。

33.7 MiB 的内核无论走 flash boot 还是 `fastboot boot`，到解压这步都放不下 →
LK 打印 `decompress kernel image fail!!!` 后 `while(1)` → 复位（表现为回 Android/重启）。
2026-12-17 反汇编原机 LK 已在二进制里确认：`0x41E19F00` 处 `mov.w r3,#0x1c00000`
（解压输出上限 28 MiB）、`0x41E1A24A` 对齐检查（`kernel_addr & 0x7FFFF`）、
`0x41E197B0` 第三段 `"64"` 判定、`0x41E1992C`/`0x41E1841C` 的 `smc 0x82000200` 跳转，
详见 [1-lk-boot-64bit.md](1-lk-boot-64bit.md) 末节。
这解释了「原机 LK 明明有 K64 路径却起不来」的实测现象，也说明**先要把 Image 压进 28 MiB**，
再谈 LK patch。

**不改原 `v168_defconfig`**：新增 `arch/arm64/configs/v168_bringup_defconfig`（kernel `20495604b`），
由 `v168_defconfig` 裁剪而来（去掉 DRM/SCSI/KVM/NFS/CIFS/BTRFS/netfilter/tracing/USB storage/HID 等，
保留 serial/MMC/ext4/initramfs/USB gadget/GPIO/pinctrl/clk/regulator/thermal 与 WMT/WiFi/BT/GPS 所需项）。
**早期实机 bring-up 测试统一用 `v168_bringup_defconfig`**（CI `kernel.yml` 的 `defconfig` 默认值已改为它；
要完整功能时显式传 `v168_defconfig`）。

| 项 | 裁剪前（`0c202129b`，用 `v168_defconfig`） | 裁剪后（`20495604b`，用 `v168_bringup_defconfig`） |
| --- | --- | --- |
| `Image` | 35,326,464 B（33.7 MiB，> 28 MiB 上限） | **23,992,832 B（22.9 MiB，✓ 放得下）** |
| `Image.gz` | 14,449,498 B | 9,784,492 B |
| `boot.img` | 16,279,552 B | **12,793,856 B** |
| CI run | 49769048087 | **49964488296**（小配置首次构建） |

## 4. 刷写与回滚（`fastboot flash boot` 与 `fastboot boot` 都已确认可用）

> 2026-12-17 修正：`fastboot boot <boot.img>` **可用**（此前记录的「不可用」作废）。
> 因此 64 位内核可以先 `fastboot boot boot.img` 在内存里试跑，不必刷 boot 分区；
> 刷 LK 仍然只能 `fastboot flash lk`。LK 已改为**双启动自适应**（按内核镜像类型选 32/64 位，
> 见 `lk/README.md` §0），同一份 `lk_64.bin` 既能起原厂 32 位 boot.img，也能起 arm64 的。
> 更正（2026-12-17 实机）：`fastboot boot` **是可用的**（用户已用它引导 Magisk patch 的 32 位 boot.img）。它引导 64 位镜像的限制来自 LK 内部：32/64 判定在平台初始化时从 **boot 分区** cmdline 解析，`cmd_boot()` 不重解析/可能不设 `g_boot_hdr` → arm64 `Image.gz` 被当 32 位 zImage 解析而失败。重建 `lk_64.bin` 实机**反复重启**，已深刷回原机 LK。
> 因此**优先用原机 LK + 正确布局的 boot.img**：原机 LK 的 bootopt 固定偏移解析对
> `bootopt=64S3,32N2,64N2` 恰好命中（`bootopt=` 后 `0x12` 即 `64N2` 的 `'6'`），
> 且 `kernel_addr=0x40080000` 满足 512 KiB 对齐，理论上可以走原机 LK 的 K64 路径。
> 验证：`fastboot flash boot boot.img` 后正常重启（**不要用 `fastboot boot` 测 64 位**：
> 原机 LK 的 `cmd_boot()` 不设置 `g_boot_hdr`，64 位分支会空指针）。

```bash
# 0) 备份当前 lk/boot（已有 android/lk.img、android/boot.img）
sha256sum android/lk.img android/boot.img

# 1) 先刷 LK（高风险：preloader/TEE 不动，但 LK 刷坏可能只能靠 MTK 下载模式）
fastboot flash lk   lk_64.bin
# 2) 再刷 boot
fastboot flash boot boot.img
fastboot reboot
```

验证 64 位（不刷 boot 分区）：

```bash
fastboot boot boot.img     # 内存里启动 arm64 内核（需已刷双启动 LK）
```

回滚：

```bash
fastboot flash lk   android/lk.img
fastboot flash boot android/boot.img
```

## 5. 串口验证点

- LK 阶段（UART0，921600n8）：出现 `[V168] bootopt kernel field: AArch64` / `[LK]jump to K64` / `jump to linux kernel 64Bit`；
- 内核阶段：`Booting Linux on physical CPU ...`、`Linux version 7.3.9 ...`（arm64）；
- initramfs：`V168 rescue initfs`、USB 串口枚举（CDC-ACM，`/dev/ttyGS0`）、`parted -l` 可用、`reboot` 生效。

## 6. 未解风险

- **secure boot**：若 preloader/ATF 强制校验 LK 签名，未签名的 `lk_64.bin` 会拒绝启动（现象：刷完停在 preloader 或直接进 fastboot）。需要确认 seccfg 未锁。
- **ATF 对 `MTK_SIP_KERNEL_BOOT_AARCH32` 的支持**：本机 `tee1.img` 有 AArch64 代码与 `bl31_plat_get_next_kernel64_ep_info`，但未反汇编确认 SMC 处理；不支持会停在 `Do nothing now! wait for SMC done`。
- **内核驱动覆盖**：`v168_defconfig` 体积大、mtk-sd/pinctrl/显示等驱动缺 mt6735 数据，首版预期只能跑到串口 + initramfs，外设后续补。
- **dtb**：`v168.dts` 基于社区 mt6735 dtsi，dtbs_check 会有未定义 compatible 的 warning，属预期。

## 7. 失败时的备选：bootshim

若 `lk_64.bin` 因签名/ATF 原因不可用，退回社区 bootshim：boot.img 的 kernel 段 = shim + arm64 程序，由 shim 自己发 SMC。见 `docs/1-lk-boot-64bit.md` §5 路径 B。

## 启动颜色标记（无串口调试，2026-12-19）

设备没有串口，无法看 earlycon/LK 日志。改为**往 LK 的 framebuffer 填颜色**来定位卡在哪一步：
物理地址 `0x7F000000`（原厂 DT `mtkfb@7f000000`，16 MiB），每次填 8 MiB（16 位 RGB565 值重复成 32 位写，
16bpp/32bpp 屏都能看出明显区别），写完刷 cache。

| 颜色 | 触发点 | 代码位置 |
| --- | --- | --- |
| 白 `0xFFFF` | `setup_arch()` 里 `paging_init()` 之后（内核已启动、线性映射可用） | `arch/arm64/kernel/setup.c` |
| 红 `0xF800` | `early_initcall` 里 WDT 提前关闭完成 | `drivers/watchdog/mtk_wdt.c` (`mtk_wdt_early_disable`) |
| 绿 `0x07E0` | `mtk_wdt` 驱动 probe（`device_initcall` 阶段，`disable-at-boot` 之后） | `drivers/watchdog/mtk_wdt.c` (probe) |
| 蓝 `0x001F` | `late_initcall` | `drivers/watchdog/mtk_wdt.c` (`v168_marker_late`) |
| 黄 `0xFFE0` | `kernel_init()` 里 `run_init_process()` 之前（即将运行 `/init`） | `init/main.c` |

辅助函数：`arch/arm64/include/asm/v168_marker.h` 的 `v168_fb_color(u16 rgb565)`。

判读：刷 `boot.img` 后看屏幕**最终停住的颜色**就是最后到达的点；**一直是原机 logo**（没变色）说明内核根本没启动
（问题在原机 LK 的 K64 路径或更早）；停在哪一色就说明卡在该色之后的下一阶段。

内核 `c79ff4f95`，CI run `50336573354` 构建成功：`boot.img` 12,931,072 B
sha256 `920c50384c6312bf8e955bd59a8bc6b877424a72551ec887653f173e93b0f5f2`（工作区 `kernel_out/boot.img`）。
