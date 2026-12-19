> **来源**：第三方 v168-linux-port 项目的实测文档（2026-12-19 由用户提供），作者已进入 64 位 Linux。
> 本仓库只做存档与对接：shim 源码在 `zimage64/`（上游 + 我们对 `main.c` 的 3 处改动），
> CI 工作流 `shim.yml`。对方后续会提 PR（内核 7.0，单独分支）。

# 42 · 不改 LK 启动 Linux 独立移植指南（zimage64 shim 方案）

> 版本：2026-12-19（依据 V168 / MT6737T / Android 6.0 原厂 LK 的实测实现整理）
> 适用对象：原厂 LK 只认"32 位 Android boot v0 镜像"、`fastboot boot` 也只按 32 位入口跳转，
> 但希望**一行 LK 都不改、不刷任何分区**，启动 64 位主线 Linux 的 MTK 机器。
> 参考实现：本仓库（`v168-linux-port`）。构建 VM 上的权威源码在 `/root/v168/` 与 `/root/mt6735/linux-v7.0.10-mt6735/`。
> 相关文档：[01-移植历程](01-移植历程.md) · [02-踩坑与解法](02-踩坑与解法.md) · [04-构建部署与验收](04-构建部署与验收.md) · [19-多核与 LK](19-热管理降频-显示修复-多核固件取证.md) · [21-看门狗](21-看门狗交接窗口加固.md) · [32-启动自愈](32-启动自愈.md) · [notes/fastboot-path-from-linux.md](../notes/fastboot-path-from-linux.md)

---

## 0. 先看结论（TL;DR）

**LK 零修改**。做法是"骗 LK 去启动一个普通 32 位 Android 内核"：

1. 用原厂 LK 自带的 **fastboot 模式**，只执行 `fastboot boot <boot.img>`（镜像进 RAM，不写 eMMC）；
2. `boot.img` 是标准 Android boot v0 头，但 kernel 位置放的是 **zimage64 shim**（32 位入口的自解压壳，[gitlab.com/sleirsgoevy/zimage64](https://gitlab.com/sleirsgoevy/zimage64)，GPL-2.0；我们只改了 `main.c`）；
3. shim 在 32 位模式下接管（MediaTek SMC 切 AArch64），依次完成：**选我们自带的 DTB → 用 DTB 的 cmdline 替换 LK 的 → arm 120 s 看门狗 → 开 MMU 解压 64 位内核 → 关 MMU/flush cache → 跳进 AArch64 内核**；
4. initramfs 地址写在 DTB 的 `linux,initrd-start/end` 里（因为 LK 不会把 ramdisk 地址告诉内核）。

本机（V168）实测用到的关键常量，换机器只需逐项替换：

| 项 | 值 | 说明 |
|---|---|---|
| boot image 格式 | Android boot **v0**，`page_size = 2048` | `ANDROID!` + 1632 B 头 |
| `kernel_addr` | **`0x40200000`** | 必须等于 shim 的链接入口 `_start`。原厂 Android boot.img 里是 `0x40008000`；我们改成 `0x40200000`，LK 会按头里的值加载并跳转（`pack_bootimg.py` 默认 `0x40008000` 是通用值，直接跑会跑飞！） |
| `ramdisk_addr` | `0x44000000` | LK 把 initramfs 放这里，DTB 的 `linux,initrd-start` 必须一致 |
| `tags_addr` | `0x4e000000` | 与原厂 boot.img 相同 |
| kernel 载荷 | `zimage64 shim + zlib(Image) + 追加 DTB` | 由 `mkzimage64` 生成 |
| 实际 cmdline | DTB `/chosen/zimage64,cmdline-override` | boot.img 头里的 cmdline 只用来哄 LK，照抄原厂 |
| 看门狗 | TOPRGU `0x10212000`，120 s | LK 不 arm，由 shim 自己 arm（见 §4.3） |
| 进 fastboot | `RTC_PDN1` bit13（PMIC `0x402c`） | Android `adb reboot bootloader` 或主线 `v168_fastboot.ko` 置位 |

**最小流程**（命令细节见 §4）：

```sh
# 1) 编译 DTB、生成内核载荷、打 boot.img
dtc -I dts -O dtb -o out/k900.dtb out/k900.pp.dts
zimage64/mkzimage64 arch/arm64/boot/Image out/k900.kernel out/k900.dtb
python3 pack_bootimg.py out/k900.kernel initramfs.cpio.gz out/k900.img \
    --kernel-addr 0x40200000 --ramdisk-addr 0x44000000 --tags-addr 0x4e000000 \
    --page-size 2048 --name 1505127327 --cmdline "$STOCK_CMDLINE"

# 2) 进 fastboot（Android 在线时），只加载到内存
adb reboot bootloader && fastboot devices && fastboot boot out/k900.img

# 3) 退出 / 回退（不写任何分区）
fastboot reboot        # 或长按电源键
```

---

## 1. 适用条件与边界

### 1.1 必须满足

| 条件 | 怎么确认 |
|---|---|
| LK 支持 fastboot，且没有锁死 `fastboot boot` | 看原厂 `lk.img` 字符串（§2.1）；实测 `fastboot devices` 能在 bootloader 模式看到设备并接受 `boot` |
| 能进入 LK fastboot（Android 的 `adb reboot bootloader` 或按键） | §4.5 三条路径 |
| 能拿到原厂 `boot.img`、`lk.img` 做对照/回退 | 备份目录（本机 `原厂备份/`） |
| 有一份能跑起来的 64 位内核 `Image`（含目标板 DTS） | 内核树 `make ... Image` |
| LK 加载内核的约定是「32 位入口 + Android boot v0」 | `mkzimage64` 方案成立的前提；若 LK 本身能直接引导 AArch64 Image，则不需要 shim |

### 1.2 不承诺 / 边界

- 本方案解决的是**引导（把 64 位内核拉起来）**；内核里外设驱动（显示、USB、WiFi、音频…）仍要照常移植。本机外设细项见 `docs/01…41`。
- 不改 LK 的 `bootopt`：MTK LK 自己会合成/重排 cmdline 并注入 `bootopt=64S3,32N2,32N2`，改 boot.img 头里那份**无效**（k85/k86 实测，见 [19-…§4.3](19-热管理降频-显示修复-多核固件取证.md)）。shim 直接把 LK 传下来的 cmdline 替换掉，所以不受影响。
- 不改 LK 的显示/时钟/引脚初始状态；本机这些"LK 留下的东西"如何处理见 [11-显示面板与GPU](11-显示面板与GPU.md)、[14-开机显示修复](14-开机显示修复-花屏与DSI命令通道.md)、[40-摄像头与闪光灯](40-摄像头与闪光灯.md)。
- **不做任何分区写入**。全程只用 `fastboot boot`。

### 1.3 安全红线

1. 只用 `fastboot boot`，**禁止 `fastboot flash`**（包括 lk、boot、system）；lk 写坏无回退。
2. `fastboot boot` 不改 eMMC；失败就 `fastboot reboot` 或长按电源 ~10 s 回 Android。
3. 设备必须有电（≥30%）；否则可能掉进"关机充电模式"（USB 只供电不枚举）。
4. 早期内核挂死时靠 shim 的 120 s 看门狗复位回 Android（§4.3），不要依赖 LK（实测 LK 在 `fastboot boot` 路径**不** arm 看门狗，见 [32-启动自愈](32-启动自愈.md)）。

---

## 2. 原理

### 2.1 判断原厂 LK 是否可走此路

```sh
# 看 LK 里有没有 fastboot / 文本菜单（本机原厂 lk.img md5 70c9a8029e2ac010242eb3b4fd248a3d）
strings -a lk.img | grep -Ei 'fastboot|boot-recovery|Boot Mode|BOOT_MENU_KEY|\[FASTBOOT\]'
# 确认没有 AOSP 的 BCB fastboot 命令（有的话也不是本方案依赖的路径）
strings -a lk.img | grep -Ei 'bootonce|boot-fastboot|fastbootd'     # 本机为空
```

本机原厂 LK 的关键行为（来自 [notes/fastboot-path-from-linux.md](../notes/fastboot-path-from-linux.md) 的静态+动态证据）：

- `RTC_PDN1`（PMIC RTC 寄存器，MT6328 `0x402c`）**bit13 = FAST_BOOT**；
  LK `boot_mode_select()` 里 `Check_RTC_PDN1_bit13()` → 置 `g_boot_mode = FASTBOOT(99)`、清掉该 bit、进 `fastboot_init()`；
- 安卓 vendor 内核 `reboot bootloader` → `arch_reset("bootloader") → rtc_mark_fast()` → 写 bit13 → WDT 复位；
- 我们主线内核侧有 `v168_fastboot.ko` 做**同一件事**（写 bit13 + 复位），因此不启动 Android 也能直接进 fastboot。

### 2.2 为什么必须有一个 shim

直接往 boot.img 里塞 `arch/arm64/boot/Image` 会失败，因为原厂 LK 在 `fastboot boot` 路径上：

| LK 的行为 | 后果 | shim 的对策 |
|---|---|---|
| 按 32 位/MTK 老协议跳入 `kernel_addr`；`bootopt=64S3,32N2,32N2` 只保证 TZ 按 32 位初始化 | AArch64 Image 无法直接作为"32 位内核"被跳入 | 入口放 32 位壳，用 MediaTek `smc #0 (r0=0x82000200, r4=1)` 切到 AArch64 |
| 传入的是 LK 自己的内置 DTB（不是我们附在 boot.img 里的） | 板级外设、initrd、cmdline 全不对 | 从镜像头 0x2c 取 `mkzimage64` 写入的 `dtb_off`，改用 `_start + dtb_off` 处自带 DTB |
| LK 自己合成/重排 cmdline 并注入 `bootopt=`；boot.img 头里的 cmdline 不是最终值 | 内核 cmdline 不受控 | `dt.c::maybe_replace_cmdline()` 删掉 `/chosen/bootargs`，把 `/chosen/zimage64,cmdline-override` 改名成 `bootargs` |
| LK 只把 initramfs 放到 `ramdisk_addr`，**不**告诉内核 | 内核找不到 rootfs / 无 initrd | DTB `/chosen/linux,initrd-start/end` 写死物理地址（由 `cpp` 注入大小） |
| `fastboot boot` 路径不 arm TOPRGU 看门狗 | 内核早期挂死 = 永久黑屏，只能长按电源 | `wdt_arm(120)` 在跳转前 arm；内核有 `CONFIG_MEDIATEK_WATCHDOG` 时接管喂狗，无则 120 s 后自动复位 |
| 内核是压缩的 `Image.gz`，LK 不会解 | — | `mkzimage64` 用 zlib 压缩 `Image`；shim 开 MMU 后在内存里解压到 2 MB 对齐地址 |

### 2.3 启动链总览

```
preloader
  └─ LK（原厂，不改）
       ├─ 正常启动 ──> boot 分区（原厂/Magisk）→ Android
       └─ fastboot 模式（RTC_PDN1 bit13 / 按键菜单）
            │  fastboot boot out/k900.img      ← 仅加载进 RAM，不写 eMMC
            ▼
   boot.img @ 0x40200000：zimage64 shim（_start，AArch32 入口）
     ├─ [0x40200000] b aarch32_trampoline      ← ARM 指令：smc 0x82000200 切 AArch64 → actual_start
     │   （同一镜像在 AArch64 下第一条解码为无害的 ands x18,x0,x0，第二条 b actual_start）
     ├─ main(dt):
     │    dt = _start + *(u32*)(_start+0x2c)   ← 用镜像自带的 DTB（忽略 LK 的 dt）
     │    wdt_arm(120 s)                       ← TOPRGU 0x10212000
     │    maybe_replace_cmdline(dt)            ← zimage64,cmdline-override → bootargs
     │    enable_mmu(_start, _start+image_size)
     │    gunzip(compressed kernel) → dst（2 MB 对齐，按 Image 的 text_offset 推算）
     │    disable_mmu(_start…) + disable_mmu(dst…)   ← flush cache
     │    return (dst << 64) | dt              ← x0=dt, x1=entry；crt.S: mov x30,x1; ret
     ▼
   64 位 Linux 内核（AArch64）@ dst，x0 = DTB 指针
     └─ 读 DTB /chosen：cmdline（bootargs）、linux,initrd-start/end
          └─ initramfs → 挂 rootfs → switch_root → Debian userspace
```

---

## 3. 物料清单

| 文件 | 作用 | 本仓库位置 |
|---|---|---|
| `crt.S` | AArch64 Image 头 + AArch32 `smc` trampoline + `_start` 入口；定义 `image_size/compressed_size/uncompressed_size` | VM `/root/v168/zimage64/crt.S` |
| `link.x` | 链接脚本：`.entry` 打头、`_end` 对齐 4096−8；实测入口落在 `0x40200000`（`.text`） | VM `/root/v168/zimage64/link.x` |
| `main.c` | shim 主体 + 我们的改动（dtb_off / 看门狗 / cache flush / beacon） | VM `/root/v168/zimage64/main.c`；本地 [tools/zimage64-main.c](../tools/zimage64-main.c)（旧快照，仅 `wdt_arm` 少 v2 改动） |
| `dt.c` / `dt.h` / `udt/` | 极简 FDT 解析/改名：`maybe_replace_cmdline()`、`resolve_property()` | VM `/root/v168/zimage64/` |
| `mmu.c` / `mmu.h` | 开/关 MMU 与 cache flush | 同上 |
| `mkzimage64.c` | 宿主机工具：压缩内核 + 追加 DTB + 回填头字段 → `out.kernel` | 同上（编译产物 `zimage64/mkzimage64`） |
| `uzlib/` | 内核态解压（GPL 兼容的 tiny inflate） | 同上 |
| `payload.bin` | 构建产物（shim `.text`，`objcopy --dump-section .text`） | 同上 |
| `pack_bootimg.py` | 打 Android boot v0 镜像 | [tools/pack_bootimg.py](../tools/pack_bootimg.py)（与 VM 副本 md5 一致） |
| `dump_hdr.py` | 打印 boot.img 头 + mkz 头（排错必备） | [tools/dump_hdr.py](../tools/dump_hdr.py) |
| `build.sh` | 一键：cpp → dtc → mkzimage64 → pack_bootimg → dump_hdr | [tools/build.sh](../tools/build.sh)（VM 用 `/root/v168/build.sh`，md5 一致） |
| `v168_fastboot.c/.ko` | 主线 Linux 侧：置/查 PMIC `RTC_PDN1` bit13 | [tools/fastboot-mode/](../tools/fastboot-mode/) |
| `boot-img.sh` / `boot-kernel.ps1` | 主机侧一键：等 adb → `adb reboot bootloader` → `fastboot boot`；或主线侧经 `v168_fastboot.ko` 直进 fastboot | [tools/boot-img.sh](../tools/boot-img.sh)、[tools/boot-kernel.ps1](../tools/boot-kernel.ps1) |
| initramfs | `initramfs.cpio.gz`，会被 LK 放 `0x44000000` | 内核构建目录/VM `/root/v168/initramfs.cpio.gz` |
| 内核 `Image` | 未压缩的 AArch64 Image | `arch/arm64/boot/Image` |
| DTB 源 | 目标板 dts，含 `/chosen` 三个属性 | VM `/root/v168/mt6735-v168-min.dts` 等 |

> `zimage64` 上游：`https://gitlab.com/sleirsgoevy/zimage64`（Copyright 2025 Sonya Sireneva，GPL-2.0）。
> 本仓库对上游的改动只有 `main.c` 的 +115 行（`git diff --stat` 可复核），其余文件原样。
> `tools/zimage64-main.c` 是 R129 之前的快照，`wdt_arm` 的 v2 逻辑（先清状态、先关再设）以 VM 文件为准。

---

## 4. 操作步骤

以下以本机 V168 为例；换机器只需替换 §5 表中的常量。

### 4.1 准备内核 Image 与 initramfs

```sh
# 内核树（路径按实际改）
export K=/root/mt6735/linux-v7.0.10-mt6735
cd $K
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j16 Image     # 注意是 Image，不是 Image.gz
ls -la arch/arm64/boot/Image
```

- `mkzimage64` 读的是**未压缩**的 AArch64 `Image`（它自己 zlib level 9 压缩）。
- initramfs 用 `initramfs.cpio.gz`；本机由 VM `/root/v168/` 产出/更新（`mkinitramfs.sh`），本文不展开。
- **`build.sh` 只打包不编译**：改了内核 `.c` 必须先手工 `make … Image`，否则产物逐字节不变（踩过的坑，见 04-构建部署 §E-1）。

### 4.2 DTS：`/chosen` 必须带的三个属性

LK 不会给内核传 initrd 位置，也不会用我们 boot.img 里的 cmdline——**这两件事都必须在 DTB 里写死**：

```dts
/ {
    chosen {
        /*
         * shim 的 dt.c 会把下面这个属性改名为 "bootargs" 并删掉旧的 bootargs；
         * 因此内核实际 cmdline 就是这里的字符串，不含 LK 自己加的 bootopt=...
         */
        zimage64,cmdline-override = "console=tty0 ignore_loglevel loglevel=8 \
            clk_ignore_unused pd_ignore_unused regulator_ignore_unused \
            iommu.passthrough=1 mtk_wdt.nowayout=1 panic=10 AUTO_REBOOT=1800";

        /* 物理地址与 boot.img 里 --ramdisk-addr 一致；end = start + initramfs 字节数 */
        linux,initrd-start = <RAMDISK_ADDR>;
        linux,initrd-end   = <RAMDISK_END>;
    };
};
```

以下假设已按 §4.1 `export K=…`、且当前目录为 `/root/v168`。

- `RAMDISK_ADDR` / `RAMDISK_END` 由 `cpp -D...` 注入（`build.sh` 的写法）：

  ```sh
  RAMDISK_ADDR=0x44000000
  RAMDISK_SIZE=$(stat -c %s /root/v168/initramfs.cpio.gz)
  RAMDISK_END=$(printf '0x%x' $((RAMDISK_ADDR + RAMDISK_SIZE)))
  cpp -nostdinc -undef -x assembler-with-cpp \
      -I $K/arch/arm64/boot/dts/mediatek -I $K/include -I /root/v168 \
      -DRAMDISK_ADDR=$RAMDISK_ADDR -DRAMDISK_END=$RAMDISK_END \
      /root/v168/mt6735-v168-min.dts /root/v168/out/mt6735-v168-min.pp.dts
  dtc -I dts -O dtb -o /root/v168/out/mt6735-v168-min.dtb /root/v168/out/mt6735-v168-min.pp.dts
  ```
- 带 `linux,initrd-start/end` 的 DTB 不能和内核 cmdline 里的 `root=/dev/ram` 冲突；本机 `root=/dev/ram` 留在原厂 cmdline 里只给 LK 看，内核实际用的是 DTB 里的 `bootargs`。
- 若 DTB 里原本有 `bootargs`，shim 会删掉它再改名，所以不会重复。
- `clk_ignore_unused pd_ignore_unused regulator_ignore_unused` 是本机必需项（`clk_disable_unused` 会关显示时钟）；换机器按平台需要调整。
- `iommu.passthrough=1` 是本机显示/IOMMU 相关项（见 [14-…](14-开机显示修复-花屏与DSI命令通道.md)），不是通用必需。

### 4.3 构建 zimage64 shim（通常只需一次）

```sh
cd /root/v168/zimage64
make CC=aarch64-linux-gnu-gcc \
     READELF=aarch64-linux-gnu-readelf \
     OBJCOPY=aarch64-linux-gnu-objcopy
# 产物：payload.bin（shim .text）、mkzimage64（宿主机 x86 工具，需要 zlib 开发包）
```

要点与校验：

```sh
readelf -h payload.elf | grep 'Entry point'          # 期望 0x40200000
readelf -SW payload.elf | grep ' \.text '           # 期望 Address = 40200000，Size ≈ 0xdff8
```

- **链接地址必须等于 boot.img 的 `--kernel-addr`**。本机 `link.x` 写 `. = 0x401ff000`，但 `.text` 按 0x10000 对齐后落在 **0x40200000**；`_start` 就在 `.text` 开头。
  → 因此 `pack_bootimg.py --kernel-addr` 必须显式传 **`0x40200000`**（脚本默认 `0x40008000` 是通用 Android 值，直接跑会跑飞）。
- 入口地址若因编译器/链接脚本变化，以 `readelf -h payload.elf` 的 Entry 为准，改 `--kernel-addr` 与之相等。
- 我们的 `main.c` 定制点（相对上游）：

  | 改动 | 位置 | 作用 |
  |---|---|---|
  | 从镜像头 0x2c 取 `dtb_off` 覆盖 LK 传入的 `dt` | `main.c` 开头 `main()` | 强制用 `mkzimage64` 追加的自带 DTB |
  | `wdt_arm(120)` / `wdt_disable()`（`WDT_DISABLE 0` 默认走 arm） | `main.c` | 见下；`WDT_ARM_SECONDS=120` |
  | 解压后两次 `disable_mmu()`（含 `dst` 解压区） | `main.c` 末尾 | flush cache，防止从旧 DRAM 取指 |
  | `fb_marker()` 左上角 24×24 色块 | `main.c` | 调试 beacon：绿=我们 arm 的；青=本来就 arm；黄=被关；品红=拒绝。**地址 `0xbf330000`/stride `2944` 是 V168 专用**，换机务必改或删 |

  **上游原本就有、我们直接沿用（不算改动）**：`crt.S` 的 AArch64 Image 头 + AArch32 SMC trampoline；`mmu.c` 的 MMU 开关与 cache 操作；`call_payloads()` / `resolve_dt_node()`（`--payload` 扩展）；`dt.c` 的 `maybe_replace_cmdline()`（把 `/chosen/zimage64,cmdline-override` 改名为 `bootargs` 并删掉旧 `bootargs`）。

- 看门狗细节（`wdt_arm`，v2）：

  ```c
  wdt[0x0c/4] = 0x3;                  /* WDT_STATUS: 清残留 irq/reset 状态 */
  wdt[0x00/4] = 0x22000000;           /* WDT_MODE: KEY | EN=0 先关 */
  wdt[0x04/4] = ((120*64) << 5) | 0x8;/* WDT_LENGTH: 512-tick 单位@32k = 1/64 s，key 0x8 */
  wdt[0x08/4] = 0x1971;               /* WDT_RST: 喂一次 */
  wdt[0x00/4] = 0x22000000 | 1;       /* WDT_MODE: KEY | EN */
  ```
  - 必须先清状态/先关再设：残留状态实测会让第一次 arm 在数秒内误复位。
  - `WDT_DISABLE=1` 时改为 `wdt_disable()`（保留死机现场但失去自愈，不推荐）。
  - 内核里若编了 `CONFIG_MEDIATEK_WATCHDOG=y` + `CONFIG_WATCHDOG_HANDLE_BOOT_ENABLED=y`，`mtk_wdt` 探测到 EN 会接管喂狗，正常启动不会被打断；没编则 120 s 到点复位回 Android，相当于一层自愈。详见 [32-启动自愈](32-启动自愈.md)。

### 4.4 生成内核载荷并打 boot.img

```sh
cd /root/v168
STOCK_CMDLINE='bootopt=64S3,32N2,32N2 console=tty0 console=ttyMT0,921600n1 root=/dev/ram vmalloc=496M androidboot.hardware=mt6735 lcm=1-nt35521_dsi_6735_H vram=13172736 printk.disable_uart=1'

# ① dtc 之后（§4.2）：
zimage64/mkzimage64 $K/arch/arm64/boot/Image out/mt6735-v168-min.kernel out/mt6735-v168-min.dtb

# ② 打 boot.img
python3 pack_bootimg.py out/mt6735-v168-min.kernel initramfs.cpio.gz k900.img \
    --kernel-addr 0x40200000 \
    --ramdisk-addr 0x44000000 \
    --tags-addr 0x4e000000 \
    --page-size 2048 \
    --name 1505127327 \
    --cmdline "$STOCK_CMDLINE"

# ③ 检查
python3 dump_hdr.py k900.img
```

为什么不用管 boot.img 头的 cmdline：**内核实际拿到的 cmdline 来自 DTB 的 `zimage64,cmdline-override`（shim 会替换掉 LK 的）**。boot.img 头里那串只用于"保持 LK 解析行为与原厂一致"；`build.sh` 的 `STOCK_CMDLINE` 写的是安卓侧 `/proc/cmdline` 那一长串（含 LK 注入的 console/lcm/vram 等），而原厂 `boot.img` 头里其实只有 `bootopt=64S3,32N2,32N2`——**写成哪种都不影响内核**。原厂 cmdline 里的 `bootopt=64S3,32N2,32N2` 由 LK 自己合成/注入，不要试图靠改它来切 32/64 位（无效）。

**实测参考：`artifacts/k830.img`（可用镜像）的实际头部**

```
file size 17211392
magic ANDROID!   kernel_size 9751400   kernel_addr 0x40200000
ramdisk_size 7455492   ramdisk_addr 0x44000000   tags_addr 0x4e000000
page_size 2048   header_version 0   name "1505127327"
cmdline = bootopt=64S3,32N2,32N2 console=tty0 console=ttyMT0,921600n1 root=/dev/ram vmalloc=496M androidboot.hardware=mt6735 lcm=1-nt35521_dsi_6735_H vram=13172736 printk.disable_uart=1
（对比：原厂 boot.img 头：kernel_addr=0x40008000，cmdline 仅 "bootopt=64S3,32N2,32N2"）

mkz: word0=0xea000012  word1=0x14000018
     text_off=0  img_size=0x223544a  magic=0x644d5241 ("ARMd")
     dtb_off=0x945450  compressed=0x93744b  uncompressed=0x16f0000
```

对照 `dump_hdr.py` 的字段解释（与 `crt.S` 头布局一致）：

| 偏移 | 字段 | 含义 |
|---|---|---|
| 0x00 | word0 | `b aarch32_trampoline`（ARM）；在 AArch64 下解码为 `ands x18,x0,x0`（无害） |
| 0x04 | word1 | `b actual_start`（ARM 下是第二条分支；AArch64 下是真正的跳转） |
| 0x08 | text_offset | `0`（mkzimage64 未改） |
| 0x10 | image_size | `0x1fffff + 载荷总大小`（shim+压缩内核+未压缩内核上界） |
| 0x18 | flags | `2` |
| 0x20 | reserved | 0 |
| 0x28/0x2c | 低 4B reserved / 高 4B **dtb_off** | `mkzimage64` 回填：追加 DTB 相对 `_start` 的偏移（字节 0x2c 起的 u32） |
| 0x38 | magic | `0x644d5241`（"ARMd"，Linux arm64 Image 魔数） |
| 0x40 | compressed_size | zlib 流长度 |
| 0x48 | uncompressed_size | 原始 `Image` 长度 |

### 4.5 进 fastboot 并启动

三条路径任选其一：

**路径 A：手机在 Android（最省事）**

```sh
adb devices                         # 看到设备
adb reboot bootloader               # 原厂内核 rtc_mark_fast() 写 RTC_PDN1 bit13 → WDT 复位
# ~2–10 s 后：
fastboot devices                    # 看到设备
fastboot boot k900.img              # 只加载到 RAM
```

**路径 B：手机已在主线 Linux（跳过 Android）**

```sh
# v168_fastboot.ko 构建（如还没有）：cd tools/fastboot-mode && make
insmod /root/v168_fastboot.ko dry=1     # 只读：打印 RTC_PDN1 / FAST_BOOT 状态（零副作用）
insmod /root/v168_fastboot.ko           # 置 bit13（不自动重启）
dmesg | tail -5                         # 确认出现 SET FAST_BOOT / 回读 bit13=1
sync; reboot -f                         # WDT/复位后 LK 直接进 fastboot（不启动 Android）
# 或一步：insmod /root/v168_fastboot.ko now=1
# 之后主机：fastboot devices && fastboot boot k900.img
```

要点（详见 [tools/fastboot-mode/README.md](../tools/fastboot-mode/README.md) 与 [notes/fastboot-path-from-linux.md](../notes/fastboot-path-from-linux.md)）：

- 模块参数：`dry=1` 只读、`clear=1` 清 bit、`unlock=1` 追加 RTC_PROT 解锁（`0x586a/0x9136`）兜底、`now=1` 写完直接 `kernel_restart()`。
- 重新 `insmod` 已加载的模块会 `EEXIST`；先 `rmmod v168_fastboot`。
- 置位后 LK 消费时会**自己清 bit**；如果没被消费（例如复位没走到 LK），下次正常启动前用 `clear=1` 清掉，避免一直进 fastboot。
- 复位类型：写 bit13 后应走 WDT 复位（`reboot -f`/`now=1`）；冷复位（拔电/长按）在无 bit13 时可能掉进 MTK 关机充电 UI。

**路径 C：无软件通道，用 LK 文本菜单**

关机 → 按住 `VOL_UP` 开机 → LK 文本菜单 → 选 **Fastboot** → `fastboot boot k900.img`。
（MTK LK `boot_mode_menu_select()`，键位来自 `cust_key.h`；本机 `VOL_UP=选择`、`VOL_DOWN=确认`。若菜单没出可试另一键。）

启动/退出：

- `fastboot boot k900.img` 后设备**离开 fastboot**（从 `fastboot devices` 消失）并开始启动内核；正常的话 ~1–3 s 见内核日志（串口/屏幕/网络）。
- 回到原系统：`fastboot reboot`（fastboot 模式下发）或长按电源 ~10 s；Android 一直在原 boot 分区，不受影响。
- 不要用 `fastboot flash`。

### 4.6 验收

| 检查 | 命令 / 期望 |
|---|---|
| 确实是 64 位内核 | `uname -m` → `aarch64`；`uname -r` 为你的 7.x 内核 |
| cmdline 来自 DTB（不是 LK 的） | `cat /proc/cmdline` 应等于 `zimage64,cmdline-override` 字符串（没有 `bootopt=...`）|
| DTB 是自带的 | `cat /proc/device-tree/model`、`ls /proc/device-tree/chosen/` 应见 `linux,initrd-start`、`bootargs` |
| initramfs 生效 | 根文件系统是 initramfs/目标 rootfs；`cat /proc/cmdline` 无 `root=/dev/ram` 残留（除非你自己写） |
| 看门狗状态 | `ls /sys/class/watchdog/watchdog0/`、`cat /sys/class/watchdog/watchdog0/state`（若内核带 mtk_wdt） |
| 从主线一键复现 | `tools/boot-kernel.ps1 -Img artifacts/k830.img`（自动选路：主线里用 `v168_fastboot.ko` 置 FAST_BOOT 位进 fastboot，或退回 `adb reboot bootloader`；然后 `fastboot boot`） |

---

## 5. 移植到新机器：必须替换的常量与检查清单

| 项 | 本机值 | 怎么找新机器的值 |
|---|---|---|
| LK 是否支持 fastboot | 有 `[FASTBOOT]`/`Boot Mode` 字符串 | `strings lk.img | grep…`（§2.1） |
| `kernel_addr` | `0x40200000`（shim 入口） | **不必等于原厂值**（原厂 Android 是 `0x40008000`）；规则是 `--kernel-addr == readelf -h payload.elf 的 Entry`，且在 RAM 合法、不与 ramdisk/解压区冲突。本机取 `0x40200000`，换机可沿用（同一 RAM 布局）或同步改 `link.x` |
| `ramdisk_addr` | `0x44000000` | 原厂 `boot.img` 的 `ramdisk_addr`；DTB `linux,initrd-start` 必须相同 |
| `tags_addr` | `0x4e000000` | 原厂 `boot.img` 的 `tags_addr` |
| `page_size` | `2048` | 原厂 `boot.img` 的 `page_size` |
| 原厂 cmdline | 见 §4.4 | `dump_hdr.py` 读原厂 `boot.img` 作参考（本机只有 `bootopt=64S3,32N2,32N2`）；**真正生效的 cmdline 写在 DTB 的 `zimage64,cmdline-override`** |
| TOPRGU/WDT | `0x10212000`；MODE key `0x22000000`，LENGTH 512-tick@32k，RST `0x1971` | 厂商内核源码/上游 `mtk_wdt.c`，或 `notes/…`；不同 SoC 地址/键值可能不同 |
| beacon 帧缓冲 | `0xbf330000`，行距 `2944` 字节 | 原厂 LK 帧缓冲/本机 DSI 分辨率；**不是本机就删掉 `fb_marker()` 调用** |
| 32→64 位切换 | MediaTek `smc #0`：`r0=0x82000200, r4=1` | 这是 MTK 专用 trampoline；别家 SoC 需换自己的入口切换（或 LK 本身支持 64 位则不用 shim） |
| 进入 fastboot 的 RTC bit | MT6328 `RTC_PDN1` bit13，PMIC `0x402c`；`RTC_PROT 0x4036`、`RTC_WRTGR 0x403c` | 厂商内核 `rtc_mark_fast()`/`Set_Clr_RTC_PDN1_bit13`；或直接用 `adb reboot bootloader` / 按键菜单，不依赖该模块 |
| initramfs 地址/大小 | `0x44000000` + size | 由 `cpp -DRAMDISK_ADDR/END` 注入 DTS |

**换机步骤清单**

- [ ] 备份原厂 `boot.img`、`lk.img`；确认 `fastboot devices` 能进、`fastboot boot` 不写分区。
- [ ] `dump_hdr.py 原厂boot.img` 记录 5 个常量（kernel/ramdisk/tags addr、page_size、cmdline）。
- [ ] 确认 zimage64 的 `link.x`/`crt.S` 产出入口 == 计划的 `kernel_addr`（`readelf -h payload.elf`）。
- [ ] 改 `main.c` 的硬件常量（WDT 基址/键值、beacon 帧缓冲或删除）——若和本机不同。
- [ ] DTS `/chosen` 三属性齐全；`cpp` 注入 initrd 地址。
- [ ] `mkzimage64 Image out.kernel out.dtb`；`pack_bootimg.py … --kernel-addr <匹配值> …`。
- [ ] `dump_hdr.py` 核对：`kernel_addr == shim Entry`，`dtb_off != 0`，`compressed/uncompressed` 非 0。
- [ ] 进 fastboot → `fastboot boot out.img` → 看日志/`uname -m`/`/proc/cmdline`。
- [ ] 失败：`fastboot reboot` 或长按电源回 Android；绝不 `fastboot flash`。

---

## 6. 常见故障排查

| 现象 | 最可能的原因 | 处置 |
|---|---|---|
| 黑屏无任何反应，设备从 USB 消失/重启回 Android | `--kernel-addr` 与 shim 链接入口不一致（常见：用了 `pack_bootimg.py` 默认 `0x40008000`） | `readelf -h payload.elf` 看 Entry；`--kernel-addr` 改成与它相等（本机 `0x40200000`） |
| 跳进内核但串口无输出 / 外设全无 / 用错板子 | DTB 不是我们那份：`dtb_off=0` 或 DTB 没 append | `dump_hdr.py` 看 `dtb_off` 非 0；确认 `mkzimage64` 第三个参数传了 dtb；确认 `main.c` 的 dtb_off 覆盖逻辑在 |
| 内核跑起来但 `cat /proc/cmdline` 还是 LK 那串（含 `bootopt=`） | DTB 里没有 `zimage64,cmdline-override`，或 shim 没执行 `maybe_replace_cmdline` | 在 DTS `/chosen` 加该属性；确认 main.c 调用了它（VM 当前 main.c 已调） |
| `Kernel panic - not syncing: VFS: Unable to mount root fs` / 找不到 initramfs | DTB 缺 `linux,initrd-start/end`，或地址/大小与 `--ramdisk-addr`、文件大小不符 | `cpp -DRAMDISK_ADDR/END` 重新生成 DTB；确认 `ramdisk_addr=0x44000000`；end 用精确字节数 |
| 启动随机死机/跑飞（同一镜像时好时坏） | 解压后的内核在 cache 里没 flush；或 `dst` 计算/对齐依赖的 `text_offset` 不对 | 确认 main.c 的 `disable_mmu(dst, dst+uncompressed_size)` 在；确保 Image 是未压缩的 `arch/arm64/boot/Image`（text_offset=0 时正常） |
| 正常启动后过 2 分钟自动重启 | 内核没接看门狗（没编 `CONFIG_MEDIATEK_WATCHDOG`/`CONFIG_WATCHDOG_HANDLE_BOOT_ENABLED`），shim 的 120 s 到点复位 | 编入 watchdog 驱动让内核喂狗；或调试阶段改 `main.c` 顶部的 `#define WDT_ARM_SECONDS` 调大 / `WDT_DISABLE 1` 重编（失去自愈，慎用） |
| 一启动几秒就复位 | WDT 残留状态；旧版 `wdt_arm` 没先清 `WDT_STATUS`/先关 | 用 VM 当前 `main.c` 的 v2 `wdt_arm`（先写 STATUS=3、先 MODE=KEY|EN=0） |
| 进不了 fastboot / 一直回 Android | 没置到 bit13（模块没写进、`EEXIST`、或复位方式不对） | `insmod v168_fastboot.ko dry=1` 看回读；先 `rmmod`；`dmesg | grep -i fast`；或走 Android `adb reboot bootloader`；或按键菜单 |
| 停在 MTK 关机充电 UI（USB 只供电不枚举） | 冷复位时 bit13 没置位（上一轮残留/复位类型不是 WDT） | 长按电源 10–15 s 重开；插电放置；确保用 WDT 复位（`reboot -f`/`now=1`）而不是拔电 |
| 显示花屏/闪烁 | 显示/IOMMU 是内核外设问题，不是引导问题 | 见 [14-开机显示修复](14-开机显示修复-花屏与DSI命令通道.md)、[11-显示面板与GPU](11-显示面板与GPU.md) |
| 改内核 `.c` 后打出来的包 md5 没变 | `build.sh` 只打包不编译 | 先手工 `make … Image`（§4.1），再 `mkzimage64`/`pack_bootimg.py` |

自检命令：

```sh
python3 dump_hdr.py out.img           # kernel_addr / ramdisk_addr / dtb_off / compressed / uncompressed
readelf -h payload.elf | grep Entry   # 必须 == kernel_addr
readelf -sW payload.elf | grep ' _start\| _end'
```

---

## 7. 安全性、回滚与已知限制

- **零刷写**：本方案所有写操作只在 RAM（`fastboot boot`）与 PMIC 的 RTC 备用寄存器一个 bit（bit13，LK 消费后自清；不消费可 `clear=1` 清）。lk、boot 分区从头到尾未动。
  - 本机 `lk` 分区 md5 与原厂一致：`70c9a8029e2ac010242eb3b4fd248a3d`；`v168-linux-port/lk.img` 同 md5。
- **回滚**：`fastboot reboot` / 长按电源；若已改到 boot 分区（本方案不会），原厂 `boot.img` 可回刷。Android 侧 Magisk boot 分区始终保留。
- **不要做的事**：`fastboot flash lk/boot`；在 LK 上写 `bootopt` 试图切 64 位（无效）；假设 LK 会 arm 看门狗；假设 LK 会把 ramdisk/DTB/cmdline 传给内核。
- **已知限制**：
  - 只适用于"LK 按 32 位 Android 协议引导"的机器；若 LK 原生支持 arm64 Image 直接引导，则不需要也不要套 shim。
  - `WDT` 与 `beacon` 地址是板级常量；换 SoC/换板必须改。
  - shim 使用 `smc 0x82000200` 切 AArch64 是 MediaTek TZ 行为；其他厂商不通用。
  - 纯软件解压需要 RAM 放得下未压缩内核（本机 24 MB）且 `dst` 2 MB 对齐区域空闲；内存紧张的板子要核算。
  - 看门狗接管依赖内核驱动（`CONFIG_MEDIATEK_WATCHDOG` + `CONFIG_WATCHDOG_HANDLE_BOOT_ENABLED`）；没编则只能靠 120 s 兜底，正常启动会被误复位。

---

## 8. 附录

### 8.1 本机一键脚本

- `tools/build.sh <dts-name> <tag>`（VM `/root/v168/build.sh`）：cpp → dtc → mkzimage64 → pack_bootimg → dump_hdr → md5。**不编译内核**。
- `tools/boot-img.sh <img>`：主机等 Android adb → `adb reboot bootloader` → `fastboot boot`。
- `tools/boot-kernel.ps1 -Img <img>`：优先走"主线 Linux → `v168_fastboot.ko` 置 bit13（校验回读）→ 复位 → fastboot"；失败自动退回 `adb reboot bootloader` 路径；都没有则报错不动。
- `tools/fastboot-mode/README.md`：`v168_fastboot.ko` 参数与用法。

### 8.2 文件与 md5（截至 2026-12-19）

```
70c9a8029e2ac010242eb3b4fd248a3d  lk.img（原厂；手机 lk 分区同此）
948195201112c0371f2666c1966df36b  tools/pack_bootimg.py（= VM /root/v168/pack_bootimg.py）
da3188cb1fd9a9322775453cfbc6064e  tools/dump_hdr.py（= VM）
fd411d7a1183b62759612b8c1cd5bf4d  tools/build.sh（= VM）
4bbbebf52d1b9be1229605947ae665a7  VM /root/v168/zimage64/main.c（当前，wdt v2）
8a8eb3a501da3f40ebea97837d0e08b4  tools/zimage64-main.c（旧快照，仅 wdt_arm v1 差别）
6102263be48142621cb3f4d93f2c49bd  VM /root/v168/zimage64/dt.c
beff3ab4aec54d376520bbc7e3977beb  VM /root/v168/zimage64/crt.S
2fe3b8abedc3486140a3e1fee699fbd0  VM /root/v168/zimage64/link.x
b421465f3757913055896d0653e80947  artifacts/k830.img（实测可用镜像，头部示例见 §4.4）
```

### 8.3 延伸阅读

| 文档 | 内容 |
|---|---|
| [notes/fastboot-path-from-linux.md](../notes/fastboot-path-from-linux.md) | 从主线直接进 LK fastboot 的完整证据链（RTC bit13、按键菜单、被否定的 BCB 方案） |
| [32-启动自愈](32-启动自愈.md) | 看门狗三层（shim arm / mtk_wdt 接管 / panic+守护）、事故记录 |
| [14-开机显示修复](14-开机显示修复-花屏与DSI命令通道.md) | LK 遗留帧缓冲/IOMMU 接管花屏的处理 |
| [19-热管理降频-显示修复-多核固件取证](19-热管理降频-显示修复-多核固件取证.md) | LK PSCI 0.2 实测、`bootopt` 为何改了无效 |
| [20-多核打通-mcusys-ACINACTM-SPM](20-多核打通-mcusys-ACINACTM-SPM.md) | LK 每次启动置 `ACINACTM=1`，内核侧清 |
| [01-移植历程](01-移植历程.md) / [04-构建部署与验收](04-构建部署与验收.md) | 整体移植与构建/部署流程 |
| `https://gitlab.com/sleirsgoevy/zimage64` | shim 上游（Sonya Sireneva，GPL-2.0） |

---

> **本仓库补充（2026-12-19）**：`/chosen` 的 `linux,initrd-start` / `linux,initrd-end` 在 7.0.10 的
> `mt6735-v168-min.dts` 里是 `<0 ADDR>`（**8 字节两个 cell**），用 `fdtput` 补的时候要写两个
> 十进制 cell（`fdtput -t u dtb /chosen linux,initrd-start 0 <十进制地址>`）——`fdtput -t u`
> 按十进制解析，写 `0x44000000` 会得到 0；写成 4 字节的 0 会让内核拿不到 initrd、initramfs 不跑。
