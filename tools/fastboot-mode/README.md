# tools/fastboot-mode —— 从主线 Linux 直接进原厂 LK fastboot（`v168_fastboot.ko`）

`v168_fastboot.ko` 是一个 out-of-tree aarch64 内核模块：它通过主线 pwrap regmap 写 MT6328
PMIC 的 RTC 备用寄存器 **`RTC_PDN1` bit13**（`FAST_BOOT`，PMIC 地址 `0x402c`），与
原厂 Android 内核 `arch_reset("bootloader") → rtc_mark_fast()` 做的事情完全一致。
下一次复位时原厂 LK 的 `boot_mode_select()` 看到该 bit → 置 `g_boot_mode = FASTBOOT(99)`、
清 bit、直接进 `fastboot_init()`（**不启动 Android**），主机即可 `fastboot boot <boot.img>`。

本模块**不是设备驱动**，是启动流程的辅助工具：配合 `docs/7-不改LK启动Linux移植指南.md`
的 zimage64 shim 路线，可以在"手机已在主线 Linux（Debian）里"时一步进 fastboot，
省掉 `adb reboot bootloader` 或按键菜单。不写任何分区；该 bit 被 LK 消费后自清。

## 构建

```sh
# 在内核树（kernel 仓 v168-7.0.10 分支，或任何 7.0.10 SMP PREEMPT aarch64 树）上构建
make KDIR=/path/to/linux-v7.0.10-mt6735
```

默认 `KDIR=/root/mt6735/linux-v7.0.10-mt6735`、`ARCH=arm64`、`CROSS_COMPILE=aarch64-linux-gnu-`。
产物 `v168_fastboot.ko`（vermagic 需与运行内核一致）。

## 使用（手机在主线 Debian 里）

```sh
insmod v168_fastboot.ko dry=1     # 只读：打印 RTC_PDN1 / FAST_BOOT bit（零副作用）
insmod v168_fastboot.ko           # 置 bit13（不自动重启）
dmesg | tail -5                   # 确认 SET FAST_BOOT / 回读 bit13=1
sync; reboot -f                   # 走 WDT 复位后 LK 直接进 fastboot（不启动 Android）
# 或一步：insmod v168_fastboot.ko now=1
# 之后主机：fastboot devices && fastboot boot <boot.img>
```

参数：

| 参数 | 作用 |
| --- | --- |
| `dry=1` | 只读 RTC_PDN1 并打印（不写） |
| `now=1` | 写完 bit13 后立即 `kernel_restart()` |
| `clear=1` | 清掉 bit13（如果它没被 LK 消费掉） |
| `unlock=1` | 先跑 RTC_PROT 解锁序列（`0x586a` / `0x9136`） |

注意：

- 重复 `insmod` 已加载模块会 `EEXIST`，先 `rmmod v168_fastboot`；
- 复位方式用 WDT 复位（`reboot -f` 或 `now=1`）；冷复位可能掉进 MTK 关机充电 UI（无 bit13 被消费时）；
- 退出 fastboot：`fastboot reboot`（回原 boot 分区启动）或长按电源 ~10 s；
- 电源键永远能救回；不会写 lk/boot 分区。

## 背景

- 机制证据链：原厂内核 `rtc_mark_fast` → RTC_PDN1 bit13 → LK `Check_RTC_PDN1_bit13()` →
  `FASTBOOT(99)` → `fastboot_init()`；以及 `fastboot reboot` / 按键菜单 / BCB 方案的对比，
  见主工程（`v168-linux-port`）的 `notes/fastboot-path-from-linux.md`。
- 启动路线见本仓库 `docs/7-不改LK启动Linux移植指南.md`；配套内核分支 `v168-7.0.10`。
