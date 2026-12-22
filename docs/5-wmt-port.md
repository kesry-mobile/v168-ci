# 5 · WMT / WiFi / BT / GPS 三合一驱动移植

- 日期：2026-12-16
- 目标：把原厂 3.18 内核里的 WMT（Wireless Management Task）+ STP + WiFi（gen2）+ BT + GPS 驱动**整套**搬进主线 7.3.9（`kernel` 仓库 `v168-7.3.9` 分支），主线缺失的 API 按主线要求改，改不动的写兼容层；用户态（`wmt_loader` / `6620_launcher`）与固件从原机 `system.img` 提取并逆向。
- 当前状态：**编译通过 + DTS 已合入 + 固件已进 initramfs + 用户态已用 Go 重写（wmtctl）**。最新 CI run `49774989404`（kernel `a8ae39d66`）产出 `boot.img=16,259,072 B`（16 MiB 余量约 518 KB）：`Image.gz=13,249,418 B`、`v168.dtb=11,858 B`、`initramfs=2,992,842 B`（`/vendor/firmware` 14 个固件 + `/sbin/wmtctl` 1,573,016 B）。内核侧 30 个提交（`296a25219..a8ae39d66`）；用户态实现见 §7「Go 版 wmtctl」。
- 相关产物：
  - 用户态/固件逆向：`artifacts/wmt/REPORT.md`、`artifacts/wmt/FILES.md`（提取 57 个文件 6.6 MB）
  - 硬件映射与 DTS 草案：`artifacts/wmt/dts/REPORT.md`、`artifacts/wmt/dts/v168-wmt.dtsi`、`v168.dts.patch`
  - 内核改动：`kernel` `v168-7.3.9` 的 `296a25219`、`ce852ae92`、`6fca867e1`、`51c36fdea`（及后续）

## 1. 结论速览（先纠正三个前提）

1. **不是外挂 MT6627 combo，而是 SoC 内建 CONSYS**。原机 DTB 有 `consys@18070000`（`mediatek,mt6735-consys`）、`btif@1100c000`、`wifi@180f0000`、`gps`（`mediatek,mt3326-gps`）；`/etc/firmware` 是 `WMT_SOC.cfg` + `ROMv2_lm_patch_*` + `WIFI_RAM_CODE_6735`，**没有** `WMT.cfg`。`mt6627/` 固件是 FM 专用；MT6627 是外挂 RF/FM die。`wmt_loader` 的 combo 表只有 6620/6628/6630，本机走 **SOC flow**。
2. **全部 built-in，没有 `.ko`**。`system.img` 没有 `/system/lib/modules/`，整个 ext4 无 `.ko`；正常启动的 `init.project.rc` 里 insmod 全注释；原机 Image 含 `wmt_detect_*`、`do_connectivity_driver_init`、`WLAN-GEN2`、`gl_cfg80211` 等 → WMT/STP/GPS/BT/FM/WLAN gen2 + detect 全是 built-in。
3. **WLAN 用 gen2，不是 gen3**。原机 Image 有 `WLAN-GEN2`/`wlan_gen2`/`gl_cfg80211`，无 `gen3`；`connectivity/Kconfig` 里 `CONSYS_6735` → `wlan/Makefile` 选 `gen2/`。README 里引用的 `wlan/gen3` 是别的平台，本次只启用 gen2（gen3 目录随全套搬入但 `CONFIG_MTK_COMBO_CHIP_CONSYS_6735` 下不编译）。

硬件通路（详见 `artifacts/wmt/dts/REPORT.md`）：

| 功能 | 总线/接口 | 关键资源 |
| --- | --- | --- |
| WiFi | **AHB HIF**（不是 SDIO） | HIF `0x180f0000`、APDMA `0x11000080`、IRQ 226；`wifi-dma`=PERI_APDMA |
| BT | **STP over BTIF（DMA）** | BTIF `0x1100c000` IRQ 90、TX/RX DMA `0x11000880/0x11000900` IRQ 113/114 |
| GPS | **STP over BTIF** | `gps` 节点无 reg/irq；GPS LNA = GPIO61（pinctrl 状态） |
| CONSYS | SoC 内部 | `0x18070000`(MCU) / `0x10212000`(AP_RGU) / `0x10000000`(infracfg_ao) / `0x10006000`(SPM)；IRQ 227(BGF)/225(WDT)；时钟 `conn`+`bus`；电源 vcn18/vcn28/vcn33_bt/vcn33_wifi |
| UART1/2、MSDC3 | 原机 DTB 里 okay，但**不参与 WMT** | uart0 才是调试口；MSDC3 是 SDIO 但 WiFi 不走它 |

## 2. 搬入的源码（kernel `296a25219`）

| 目录 | 内容 | 规模 |
| --- | --- | --- |
| `drivers/misc/mediatek/connectivity/common` | WMT 核心（`wmt_core/ctrl/exp/func/lib`、`wmt_ic_66xx`、`stp_core/exp`、`btm_core`、`psm_core`）、`linux/`（`wmt_dev`、`stp_uart/sdio/btif`、`stp_chrdev_bt`、`hif_sdio`、`stp_dbg`、`wmt_idc`）、`common_detect/`、`mt6735/`（`mtk_wcn_consys_hw.c`、`wmt_plat_alps.c`） | 95 文件 1.9 MB |
| `drivers/misc/mediatek/connectivity/gps` | `gps.c`（/dev/gps 平台驱动）、`gps_emi.c`、`stp_chrdev_gps.c`（/dev/stpgps） | 5 文件 |
| `drivers/misc/mediatek/connectivity/wlan/gen2` | WLAN gen2 全套：`common/`、`include/`、`mgmt/`、`nic/`、`os/linux/`（`gl_*.c`、`hif/ahb`、`plat/mt6735`） | 167 文件 |
| `drivers/misc/mediatek/connectivity/wlan/wmt_chrdev_wifi.c` | `/dev/wmtWifi`（major 153） | 1 文件 |
| `drivers/misc/mediatek/connectivity/ant`、`fmradio`、`wlan/gen3` | 全套一并搬入（本机不启用：`CONFIG_MTK_COMBO_ANT`/`MTK_FMRADIO` 未开；gen3 不编译） | 44+文件 |
| `drivers/misc/mediatek/btif` | BTIF（`mtk_btif.c`、`mtk_btif_exp.c`、`btif_plat.c`、`btif_dma_plat.c`） | 14 文件 |
| `drivers/misc/mediatek/include/mt-plat` | 原厂 `mt-plat`/`mach` 头文件（`mt_gpio.h`、`mt_pm_ldo.h`、`mt_clkmgr.h`、`aee.h`、`mt_gpt.h`、`emi_mpu.h`…） | 111 文件 1.5 MB |

总计 **517 个 connectivity 文件 + 14 个 btif 文件 + 111 个头文件，约 39 万行**（`wc -l` 392,668 行，含 gen3/fmradio/ant）。

构建接入：

- 新增 `drivers/misc/mediatek/Kconfig`（`MTK_PLATFORM`、`ARCH_MT6735` 兼容符号 + source `btif/Kconfig`、`connectivity/Kconfig`）与 `Makefile`（`MTK_PLATFORM := mt6735`、`obj-$(CONFIG_MTK_BTIF) += btif/`、`obj-$(CONFIG_MTK_COMBO) += connectivity/`）。
- 挂到 `drivers/misc/Kconfig` / `drivers/misc/Makefile`。
- `arch/arm64/configs/v168_defconfig` 新增：`MTK_PLATFORM="mt6735"`、`MTK_BTIF=y`、`MTK_COMBO=y`、`MTK_COMBO_CHIP_CONSYS_6735=y`、`MTK_COMBO_COMM=y`、`MTK_COMBO_COMM_UART=y`、`MTK_COMBO_COMM_SDIO=y`、`MTK_COMBO_BT=y`、`MTK_COMBO_GPS=y`、`MTK_COMBO_WIFI=y`、`MTK_GPS_SUPPORT=y`、`MTK_GPS=y`、`MTK_WAPI_SUPPORT=y`、`MTK_WIFI_MCC_SUPPORT=y`；`CONFIG_CFG80211` 从 `m` 改 `y`（WLAN gen2 是 built-in）；`CONFIG_MTK_GPS_EMI` 暂关（原机无 gps_emi，consys 预留仅 1 MiB）。

## 3. 主线适配与兼容层

### 3.1 兼容层（`drivers/misc/mediatek/compat/wmt_compat.h`）

由 `connectivity/Makefile` 与 `btif/Makefile` 用 `-include` 强制包含（原厂代码依赖隐式包含）。内容：

| 兼容项 | 主线现状 | 兼容做法 |
| --- | --- | --- |
| `struct timeval` / `do_gettimeofday()` | 内核态已移除 | 定义 `struct timeval` + 用 `ktime_get_real_ts64()` 实现 `do_gettimeofday()`（原厂 9 处调用不改） |
| `class_create(THIS_MODULE, name)` | 只接受 `name` | 宏转成单参数（10 处调用不改） |
| `set_fs()` / `get_fs()` / `mm_segment_t` / `KERNEL_DS` / `get_ds()` | 5.10 已移除 | 空操作宏（`kernel_read/write` 现在直接吃内核指针） |
| `dma_zalloc_coherent()` | 已并入 `dma_alloc_coherent`（清零） | 宏别名 |
| 隐式 `strncpy/memcpy/...` | GCC 14 默认 `-Werror=implicit-function-declaration` | 强制包含 `linux/string.h`、`slab.h`、`delay.h`、`io.h`、`errno.h`、`jiffies.h` |

### 3.2 按主线要求改的源码点（能改的都改，不塞兼容层）

| 位置 | 改动 |
| --- | --- |
| `connectivity/Kconfig`、`btif/Kconfig` | `---help---` → `help`；`tristate"..."` 补空格 |
| `connectivity/common/Makefile` | 去掉 `-Werror`（主线新编译器警告更多） |
| `connectivity/Makefile` | 补 `mt-plat`/`mach`/`compat` include 路径与 `-include wmt_compat.h` |
| `btif/common/mtk_btif.c` | `platform_driver.remove` 改 `void`；`DRIVER_ATTR` → `DRIVER_ATTR_RW` + `flag_show/flag_store` |
| `common_main/linux/osal.c` | `init_timer`+直接赋 `function` → `timer_setup()` + trampoline（保留原厂 `VOID(*)(ULONG)` 回调类型，3 个回调不改） |
| `wlan/gen2/os/linux/gl_kal.c` | `kalOsTimerInitialize` 改 `timer_setup()` + trampoline → `kalTimeoutHandler(ULONG)` |
| `drivers/misc/mediatek/Kconfig` | 新增 `ARCH_MT6735` 兼容符号（vendor Makefile/源码大量 `#if defined(CONFIG_ARCH_MT6735)`，如 SRAM size、consys 寄存器偏移、PDMA、gps_chrdev） |

> `CONF_HIF_LOOPBACK_AUTO=0`，`wlan/gen2/os/linux/hif/ahb/ahb.c` 的 `init_timer` 不编译；`fmradio`/`gen3` 不编译，其 `init_timer`/`timeval` 暂未改。

## 4. 编译状态（CI `kernel.yml`，`workflow_dispatch`）

| run | kernel commit | 结果 | 暴露的问题 → 处理 |
| --- | --- | --- | --- |
| 49743704057 | `296a25219` | fail | Kconfig `---help---` → 改 `help` |
| 49744219952 | `ce852ae92` | fail | btif 18 错：`timeval`/`do_gettimeofday`/`class_create`/`remove` 返回类型/`DRIVER_ATTR`/`dma_zalloc_coherent` → 兼容层 + 按主线改 |
| 49745741563 | `6fca867e1` | fail | `mtk_btif_exp.c` 隐式 `strncpy`（GCC 14 当错误）→ 发现主线 `linux/string.h` 已无 `strncpy` → compat 自实现 + `strnicmp` 别名 |
| 49747677222 | `51c36fdea` | fail | 同上（`string.h` 已补但 `strncpy` 不在其中）；同时加 `ARCH_MT6735`、关 `GPS_EMI` |
| 49749551936 | `42100aebe` | fail | 5 错：`mt-plat/...` include 缺上级 `-I`；`linux/of_gpio.h`、`linux/wakelock.h` 缺 → compat 头；`gps.c`/`ahb.c`/`wmt_detect.c`/`consys` 的 `remove` 改 `void` |
| 49750187771 | `bcdbdd228` | fail | 10 错：`wmt_plat_get_soc_chipid` 未声明 → **根因：主线 kconfig 的 auto.conf 字符串不带引号**，vendor Makefile 的 `$(filter "CONSYS_%",...)` 全部不匹配 → 去掉 filter 引号；`osal.c` `show_stack` 3 参数、`from_timer`/`del_timer*`/`timer->data`；`stp_chrdev_gps` 的 `wakeup_source_init` → 改 compat `wake_lock` |
| 49750904752 | `905b2b17f` | fail | 11 错：`pinctrl_lookup_state` 缺 include；`mt_vcore_dvfs.h`/`mt_clkbuf_ctl.h` 缺 → compat 占位头；`osal.c` timer API 改名（7.3.9：`from_timer`→`timer_container_of`、`del_timer*`→`timer_delete*`）→ compat 宏 |
| 49752051246 | `f994b8a62` | fail | 15 错：`stp_uart.c` 旧 TTY ldisc API → 按主线改（`tty_ldisc_ops.num`、`receive_buf`/`ioctl`/`read` 新签名、`tty_register_ldisc(&ops)`、`n_tty_ioctl_helper` 3 参数）；gen2 `ACPI_STATE_D0..D3` 与内核 ACPI 宏冲突 → 改名 `WLAN_ACPI_STATE_*`；`linux/ftrace_event.h` 缺 → 关 MET profiling + 空 compat 头 |
| 49752875928 | `eefed31ca` | fail | 2 错：`stp_uart_ldisc` 局部 static 不可见 → 提到文件作用域；`<stddef.h>` → compat |
| 49753515519 | `8a917e03a` | fail | 4 错：`mmc_card_removed` 主线只在 mmc core 内部 → compat 展开；gen2 用 `IEEE80211_BAND_*`，主线已改 `NL80211_BAND_*` → compat 别名 |
| 49754234195 | `b58f6f70c` | fail | 4 错：`stp_sdio.c` 的 `file_operations` 不能传给 `proc_create` → 改 `proc_ops`；`sched_clock` 缺 `linux/sched/clock.h` → compat include |
| 49754966197 | `29bc24b6f` | fail | 24 错，**进入 WLAN cfg80211 层**：`gl_init.c` 的 `cfg80211_ops` 回调签名与 3.18 不一致（`change_station`/`add_station`/`del_station`/`mgmt_tx`/`sched_scan`/`scan_done`/`set_wiphy_params`/`set_monitor_channel` 等）、`mgmt_frame_register` 已移除、`WIPHY_FLAG_SUPPORTS_SCHED_SCAN` 已移除、`cfg80211_sched_scan_stopped` 多一个参数、`cfg80211_scan_done` 参数变化；`stp_dbg.c` 旧 genl API（`GENL_ID_GENERATE`/`genl_register_family_with_ops`）；`wmt_dbg.c` `proc_create` 用 `file_operations`；`version.h` 一处宏用法。**下一步重点 = gl_init.c/gl_cfg80211.c/gl_p2p_cfg80211.c 的 cfg80211 适配** |

| 49756334197 | `4fbf262c8` | fail | 9 错：`access_ok` 3 参、`FB_EVENT_BLANK`、`proc_ops`、`mt_sleep.h` |
| 49756984840 | `7f7aaec01` | fail | 16 错：gl_kal 的 `show_stack`/`last_rx`/`netif_rx_ni`/`roamed_bss`/`disconnected`/`timespec`/`wake_reason_t`；`ioremap_nocache` |
| 49757883510 | `4a3b73667` | fail | 47 错：`station_parameters`→`link_sta_params`、`STATION_INFO_*`、`nla_parse_nested`/`cfg80211_vendor_event_alloc` 新签名、`scan_plans[0].interval` |
| 49758600204 | `269e0ccd0` | fail | 4 错：`gl_proc` 的 `copy_from_user` 目标缓冲区太小（主线 fortified usercopy）→ 按缓冲区夹紧 |
| 49759266610 | `ed945a5b8` | fail | 1 错：`procCountryWrite` 第 4 处 |
| 49759923516 | `06af071cc` | fail | 19 错：**P2P cfg80211_ops**（另一张 ops 表）→ 同 WLAN 的适配（wdev/link_id/cookie/change_beacon/stop_ap/set_channel/bitrate/txpower/mgmt_frame_regs） |
| 49760760550 | `82d062966` | fail | 17 错：`gl_p2p_ioctl.h` 里 P2P 回调声明还是旧签名 → 同步 |
| 49761409860 | `91d9bd497` | fail | 4 错：P2P 残留 `*cookie`/`ndev`/`STATION_INFO_INACTIVE_TIME` |
| 49762046172 | `4f1a450b3` | fail | 4 错：`gl_p2p_kal` 的 `cfg80211_new_sta`/`del_sta` 要 wdev、`disconnected` 6 参、`ASSOC_REQ_IES` |
| 49762621813 | `2a70e0836` | fail | 1 错：主线无 `NL80211_STA_INFO_ASSOC_REQ_IES`（用 `assoc_req_ies_len` 自动带 `NL80211_ATTR_IE`） |
| 49763297722 | `cdbc988e7` | fail | 8 错：`tdls.c` 用 `link_sta_params`、`last_rx`、`netif_rx_ni` |
| 49763942009 | `e3b2dd131` | fail | **编译通过**，链接失败：`aee_kernel_dal_api`/`aed_combo_exception_api`/`aee_kernel_warning_api`/`hps_set_cpu_num_base`/`pmic_set_register_value`/`emi_mpu_set_region_protection` undefined → `compat/wmt_compat_stubs.c` 提供 stub |
| 49764905593 | `5f4942d70` | fail | compat stub 缺 `mt-plat` include 路径 |
| 49765249030 | `0443c3daf` | fail | 1 个 undefined：`aee_kernel_warning_api` |
| 49767313024 | `44fc09c19` | success | **DTS 合入**（`v168-wmt.dtsi` + `v168.dts` 末尾 include）：`v168.dtb` 9,837→11,858 B，boot.img 16,281,600 B |
| **49769048087** | **`0c202129b`** | **success** | **固件进 initramfs + 给 boot.img 腾空间**：`CONFIG_EFI`/`CONFIG_KALLSYMS_ALL` 关掉（Image.gz 14,449,490→13,664,860 B）；initfs 加 14 个 WMT 固件到 `/vendor/firmware` + 原厂用户态占位；`initramfs=2,348,919 B`、`boot.img=16,029,696 B`（余量 747 KB）、`kernel_release=7.3.9-v168-g0c202129b5f1` |
| **49774989404** | **`a8ae39d66`** | **success** | **Go 版 wmtctl 进 initramfs**：CI 加 `actions/setup-go` + `GOARCH=arm64 CGO_ENABLED=0` 构建（1,573,016 B）；`initfs` 打到 `/sbin/wmtctl`、`/init` 启动时自动跑 `wmtctl all`；defconfig 关 `MD/DM/RAID/KEXEC`（Image.gz 13,664,860→13,249,418 B）；`boot.img=16,259,072 B`、`kernel_release=7.3.9-v168-ga8ae39d66792` |
| **49765937534** | **`403112d90`** | **success** | **内核编译 + initramfs + boot.img 打包全部通过**：build 2m48s（ccache 命中，hits 8551/12622），`kernel_release=7.3.9-v168-g403112d90171`，`boot.img=16,279,552 B`，cmdline=`bootopt=64S3,32N2,64N2 console=ttyS0,921600n8 earlycon`，artifact `v168-kernel`（46.7 MB zip） |

> 经验：① 编译适配共 27 个提交，跨越 16 轮 CI（错误 18→15→11→4→4→2→24→47→19→17→4→4→8→0）；② 主线 7.3.9 相对 3.18 的 API 变化点：`timeval/do_gettimeofday`、`class_create`、`set_fs`、`dma_zalloc_coherent`、`strncpy`、`from_timer`、`del_timer*`、`show_stack`、`tty_ldisc_ops`、`proc_create`、`of_get_named_gpio`、`wakeup_source_init`、`sched_clock`、`IEEE80211_BAND_*`、`mmc_card_removed`；③ vendor Makefile 依赖的旧 kconfig 行为（auto.conf 带引号的字符串）在主线不存在，`filter "CONSYS_%"` 必须去引号；④ 每次改 defconfig 会换 ccache key（全量重编 ~8 分钟），只改源码时命中缓存（~1–2 分钟/轮）。

## 5. 用户态与固件（`artifacts/wmt/REPORT.md`）

- **提取**：`firmware/`（`WMT_SOC.cfg`、`WIFI_RAM_CODE_6735`、`ROMv2_lm_patch_1_0/1_1_hdr.bin`、`mt6627/` FM 固件）、`bin/`（`wmt_loader`、`6620_launcher`、`stp_dump3`、`mtk_agpsd`、`wifi2agps`、`wpa_supplicant`、`wpa_cli`、`autobt`、`6620_wmt_lpbk`、`6620_wmt_concurrency`）、`lib/`（`libbt-vendor.so`、`bluetooth.default.so`、`libhardware_legacy.so`、`gps.mt6737t.so`、`libwifitest.so` 等）、`etc/`（`/etc/wifi/*`、init rc、`mt6627_fm_cust.cfg`、`agps_profiles_conf2.xml`）。
- **`wmt_loader`**（17,968 B，ARM PIE/Thumb-2）：**不写固件、不 insmod**；流程 = open `/dev/wmtdetect` → 读 `persist.mtk.wcn.combo.chipid` → 无效则 `PWR_ON`/`EXT_CHIP_DETECT` → `GET_CHIP_ID` 或 `GET_SOC_CHIP_ID`（MT6735=0x0321）→ 写回 property → `DO_SDIO_AUDOK` → `PWR_OFF` → `SET_CHIP_ID` → `unlink /dev/wmtWifi` → 归一化 chipid（0x321/0x335/0x337→0x6735）→ `MODULE_CLEANUP`+`DO_MODULE_INIT`（内建时为空操作）→ `setprop service.wcn.driver.ready yes`。ioctl：`0x80047700 GET_CHIP_ID`、`0x40047701 SET_CHIP_ID`、`0x80047702 EXT_CHIP_DETECT`、`0x80047703 GET_SOC_CHIP_ID`、`0x80047704 DO_MODULE_INIT`、`0x80047705 MODULE_CLEANUP`、`0x80047706 EXT_CHIP_PWR_ON`、`0x80047707 EXT_CHIP_PWR_OFF`、`0x80047708 DO_SDIO_AUDOK`。
- **`6620_launcher`**（31,256 B）：内核 WMT 驱动的用户态代理。等 `service.wcn.driver.ready` → open `/dev/stpwmt` → SOC flow：`SET_PATCH_NAME`、`SET_STP_MODE(0x23=BTIF+FM_COMM)`、coredump 配置 → `SET_LAUNCHER_KILL(0)`、`ioctl(0x8004a01c)`（非 0 起上电线程）→ `poll` 循环。内核 `WMT_read()` 下命令串（`open_stp/close_stp/rst_stp/srh_patch/baud_...`），launcher 执行后 `write "ok"`。**SOC/BTIF 下实际只有 `srh_patch`**：扫 `/system/etc/firmware/ROMv2_lm_patch*`，按大端版本号比对，`SET_PATCH_NUM/SET_PATCH_INFO` 把路径交给内核，内核 `wmt_ctrl_get_patch()` 用 `filp_open` 读文件经 STP 下发。
- **`/dev/wmtWifi`**：写 `'1'`→`wmt_func_on(WIFI)`、`'0'`→off、`'S'/'P'`→STA/P2P、`'A'`→AP；由 `libhardware_legacy.so`（`wifi_change_driver_state`）与 `libwifitest.so` 写；**`wpa_supplicant` 不碰它**，用 `-Dnl80211` 操作 `wlan0`（控制口 `/data/misc/wifi/sockets`）。
- **BT**：`Bluetooth.apk → libbluetooth_jni → bluetooth.default.so → libbt-vendor.so → libbluetooth_mtk(_pure).so → /dev/stpbt`（192,0，ioctl `0xc004b000/1/2/3`）；原镜像**没有** `/system/bin/bluetoothd`（init rc 有定义，待真机确认）。
- **GPS**：`mnld` 用 `/dev/stpgps`（191,0，ioctl 6..12）；`/dev/gps` 是 `mt3326-gps` 平台驱动；HAL `gps.mt6737t.so` 走 socket；`wifi2agps` 送 WiFi 扫描。

## 6. DTS（已合入内核，`artifacts/wmt/dts/` 为原始草案）

合入提交：kernel `44fc09c19`：
- `arch/arm64/boot/dts/mediatek/v168-wmt.dtsi`：PMIC LDO 占位（`regulator-fixed` vcn18/vcn28/vcn33_bt/vcn33_wifi）、`conn_clk` dummy、`&consys`（reg 4 段 / 227+225 中断 / `power-domains = <&spm MT6735_POWER_DOMAIN_CONN>`）、`&wifi`（AHB `0x180f0000`、IRQ 226、`wifi-dma`）、`&btif`（`0x1100c000`、IRQ 90、TX/RX DMA、`CLK_PERI_BTIF`）、`&gps`（STP over BTIF、LNA GPIO61、可选 pinctrl）、`&{/reserved-memory/consys-reserve-memory}` 补 `compatible`。
- `v168.dts` 末尾 `#include "v168-wmt.dtsi"`。
- CI `dtbs` 通过：`v168.dtb` 11,858 B。

原始草案与逐条依据仍在 `artifacts/wmt/dts/`（`v168-wmt.dtsi`、`v168.dts.patch`、`REPORT.md`）。

- 集成方式：`v168.dts` **末尾** `#include "v168-wmt.dtsi"`（因为要用 `&{/reserved-memory/consys-reserve-memory}` 给 `v168.dts` 里已有的预留内存节点补 `compatible = "mediatek,consys-reserve-memory"`——原机 DTB 有、主线 `v168.dts` 漏了；没有它 `gConEmiPhyBase=0`，WMT 拒绝上电）。
- 节点：`consys@18070000`（reg 4 项顺序必须是 MCU/AP_RGU/infracfg_ao/SPM，驱动 `of_iomap(0..3)` 直接赋值；IRQ 227/225；`conn`+`bus` 时钟；4 个 supply；pinctrl gps_lna 状态）、`wifi@180f0000`（IRQ 226、`wifi-dma`=PERI_APDMA）、`btif@1100c000`+`btif_tx`/`btif_rx`、`gps`（`mediatek,mt3326-gps` 与 `mediatek,gps` 双 compatible）、`conn_clk` dummy fixed-clock、`vcn18/vcn28/vcn33_bt/vcn33_wifi` fixed-regulator 占位。
- 明确**不加** `mediatek,connectivity-combo`（原机没有；加了会走外部 combo 的 GPIO 上电/复位路径）。

## 7. 主线缺口（按优先级，来自 `artifacts/wmt/dts/REPORT.md`）

**P0**
1. **PMIC（P0，实机能否上电的关键）**：主线无 MT6735 pwrap、无 MT6328 regulator；`mtk_wcn_consys_hw.c` 无条件调 `pmic_set_register_value()/hwPowerOn()/hwPowerDown()`。
   - 现状：`drivers/misc/mediatek/compat/wmt_compat_stubs.c` 提供 stub；`pmic_set_register_value()` 会打印前 32 次「原厂驱动想写的寄存器/值」（`WMT-PMIC(stub)`），实机串口可据此对照原机 LDO 上电序列，但不真正写 PMIC。
   - DTS 用 `regulator-fixed` + `regulator-always-on` 满足 `regulator_get("vcn18"/"vcn28"/"vcn33_bt"/"vcn33_wifi")`，**并不真的开关 LDO**。
   - 因此：若 bootloader/preloader 没留开这些 LDO，WiFi/BT/GPS 仍上不了电。下一步二选一：① 确认 bootloader 留开（看 consys 上电日志 / 量电压）；② 补 pwrap + MT6328 regulator 驱动（工作量大，P2）。
   - 另外 `hwPowerOn()/hwPowerDown()` 仍可能被其它未移植模块引用（目前链接通过，说明这批代码没用到）。
2. **驱动适配点**：`conn` 时钟（主线无 SCP_SYS_CONN → 草案用 dummy clock + `power-domains`，后续改驱动用 `devm_clk_get_optional`）；pinctrl（无 `pinctrl-mt6735` → `devm_pinctrl_get()` 失败/`-EPROBE_DEFER`，需先把驱动改成 pinctrl 可选 + `IS_ERR()` 判断，或补 pinctrl-mt6735）；`wmt_loader` 缺失时 `g_chip_type=INVALID` 且 `gpio_ctrl_info` 零初始化（userspace 调 PWR_ON/DETECT 会操作 GPIO0）；固件路径 `/vendor/firmware/` vs 原机 `/etc/firmware/`（改驱动或按原路径放 initramfs）。
3. `CONFIG_MTK_GPS_EMI` 已先关（原机无 gps_emi、预留 1 MiB 冲突）。

**P1**：`pinctrl-mt6735` + pinfunc（GPS LNA、UART1/2、MSDC3）；`mtk-sd` 的 MT6735 SoC 数据（只影响 MMC）；MT6328 regulator。

**用户态：Go 版 `wmtctl`（已实现，`v168-ci/wmt/`）**：原厂 `wmt_loader`/`6620_launcher` 是 Android bionic 程序（`PT_INTERP=/system/bin/linker`），在 musl initramfs 里不能执行。按 `artifacts/wmt/REPORT.md` 的逆向结果，用 Go 重写了它们调用的内核接口，编译成 arm64 静态二进制进 initramfs 的 `/sbin/wmtctl`（1,573,016 B）：

   - `wmtctl loader`：`/dev/wmtdetect` 上 `GET_SOC_CHIP_ID`(0x80047703) → `SET_CHIP_ID`(0x40047701) → `MODULE_CLEANUP`(0x80047705) → `DO_MODULE_INIT`(0x80047704)。内核 `connectivity/Makefile` 已定义 `MTK_WCN_REMOVE_KERNEL_MODULE`，所以 `DO_MODULE_INIT` 会真正执行 `do_connectivity_driver_init()`：置 chip_type=SOC 并初始化 WMT/BT/GPS/WLAN 驱动。chipid 归一化：0x0321/0x0335/0x0337→0x6735、0x0326→0x6755、0x0279→0x6797。
   - `wmtctl launcher`：`/dev/stpwmt` 上 `SET_PATCH_NAME(空)`(0x4008a004) + `SET_STP_MODE(0x23=BTIF+FM_COMM)`(0x4004a005) + `SET_LAUNCHER_KILL(0)`(0x4004a00d)，然后 poll/read 命令串。`srh_patch` 时扫描 `-p` 目录（默认 `/vendor/firmware`）里的 `ROMv2_lm_patch*`：offset 0x18 的 byte0 高半字节=patch 总数、低半字节=下载序号，后 3 字节进 `WMT_PATCH_INFO.addRess`（byte0 清零），用 `SET_PATCH_NUM`(0x4004a00e) + `SET_PATCH_INFO`(0x4008a00f) 交给内核，回 `ok`；**固件字节由内核自己 `filp_open` 读并经 STP 下发**。`open_stp`/`close_stp`/`rst_stp`/`baud_*` 直接回 `ok`。
   - `wmtctl wifi on|off`：`/dev/wmtWifi` 写 `'1'`/`'0'`（内核 `mtk_wcn_wmt_func_on/off(WMTDRV_TYPE_WIFI)`）。
   - `initfs/init`：`/dev/wmtdetect` 存在时后台执行 `wmtctl all`，日志在 `/tmp/wmt.log`。
   - **ioctl 号按 64 位内核算**（`char*`=8）：`SET_PATCH_NAME=0x4008a004`、`SET_PATCH_INFO=0x4008a00f`（原厂 32 位用户态是 `0x4004a004`/`0x4004a00f`）。
   - 待做：`wmtctl wifi on` 之后拉起 `wpa_supplicant`（musl 用户空间阶段）；BT/GPS 由 BlueZ `bluetoothd`、`mnld` 打开 `/dev/stpbt`、`/dev/stpgps`；`0x8004a01c`（nr=28，原机内核特有）语义未确认，暂不调用。

**P2**：WLAN cfg80211/nl80211 实机验证、BT SCO（btcvsd）/FM 音频、EMI MPU、WDT coredump。

## 8. 下一步

1. ~~CI 编译适配~~（已完成：run `49765937534`）。
2. ~~DTS 合入~~（已完成：kernel `44fc09c19`，`v168.dtb` 11,858 B）。
3. ~~initramfs 固件~~（已完成：`/vendor/firmware` 14 个文件）。
4. ~~用户态~~（已完成：Go 版 `wmtctl`，run `49774989404`）。
5. **实机验证**：刷 `lk_64.bin` + 新 `boot.img`，串口看 `[wmtctl] loader 完成`、`launcher 就绪`、`/dev/stpwmt`/`/dev/wmtWifi`/`/dev/stpbt`/`/dev/stpgps` 是否创建、`/tmp/wmt.log` 有无 `srh_patch`。
6. **WLAN 起网**：`wmtctl wifi on` 后看 `wlan0` 是否出现；随后接入 `wpa_supplicant`（musl 用户空间，P3）。
   - **5GHz 支持情况（2026-12-22 源码分析）**：驱动代码本身是双频的 —— `CFG_SUPPORT_AIS_5GHZ=1`、`mtk_5ghz_channels[]`（UNII 36-165）、`wiphy->bands[NL80211_BAND_5GHZ]`，`wlanLoadManufactureData()` 里还有 "Workaround for supporting 5G" 强制 `ucEnable5GBand = ucSupport5GBand = 1`、`fgEnable5GBand = TRUE`（wlan_lib.c:4499-4513），所以 `iw list` 能看到 Band 2。**但是否真能收发 5G 看射频前端/校准**：这台是 MT6735/MT6737T 的 CONSYS（芯片 ID 0x6735，`NIC_INF_NAME` 原为 `mt6625_%d` → MT6625 系列射频，`WIFI_RAM_CODE_6735` 固件）——MT6625L 这一代是 1T1R 802.11b/g/n 2.4GHz only（5G 需要 MT6630/MT6631），**更正（2026-12-22 实机确认 5G 是支持的，同一固件）**：5G 没出来不是射频问题 —— 实机 `iw list` 里 phy1（P2P wiphy）有 Band 2，而主接口 `mt6625_0` 在 phy0（只有 Band 1）；根因是 rootfs 缺 `/etc/firmware/nvram/WIFI`（驱动 `glLoadNvram` 读不到 → `wlanLoadManufactureData()` 开头的 NVRAM 版本检查直接 `return WLAN_STATUS_FAILURE` → `fgEnable5GBand` 保持 FALSE → `gl_init.c:3032` 把主 wiphy 的 `bands[5GHZ]` 置 NULL）。修：kernel `103749eb7d` 在 `fgNvramAvailable==FALSE` 时跳过版本检查。（之前“MT6625L 2.4G only”的推断作废。）实机判定命令：`iw list | grep -A12 'Band 1'`（有没有 Band 2 5170-5835）、`iw reg get`（监管域；默认 world 域里有 5G 36-48/149-165）、`iw dev wlan0 scan | grep -E 'freq:|SSID'`（有没有 5xxx 频率的 AP）。另外 rootfs 里**没有** `/etc/firmware/nvram/WIFI`（原机 nvram 分区里的 WIFI 校准/国家码数据，驱动 `glLoadNvram` 读这个路径；可后续从 `android/nvram.img` 提取 APCFG/APRDEB/WIFI 补上）。固件 capability 事件 `ucFeatureSet` 的 5G 位若没置，`wlanQueryNicCapability` 会先置 `fgEnable5GBand=FALSE`，但随后被上面的 workaround 覆盖成 TRUE。
- **2026-12-21 实机结论（重要）**：`wmtctl wifi on` 这一步**不能省** —— `wlan_gen2` 加载后只是 `platform_driver_register("mt-wifi")` → 匹配 DT `wifi@180f0000`（`compatible = "mediatek,wifi"`）→ `HifAhbPltmProbe` → `mtk_wcn_wmt_wlan_reg()` 把 `wlan_probe_cb = HifAhbProbe` 登记给 WMT；**真正的 `wlanProbe`（→ netdev `wlan0`）只在 WMT 打开 WIFI 功能时被调用**：`/dev/wmtWifi` 写 `'1'` → `mtk_wcn_wmt_func_on(WIFI)` → `wmt_func_wifi_on()` → `mtk_wcn_wlan_probe()` → `HifAhbProbe` → `pfWlanProbe` → `wlanProbe`。原机由 `libhardware_legacy.so` 的 `wifi_change_driver_state()` 写；rootfs 的 `v168-wmt-up.sh` 原来只做 loader + `modprobe wlan_gen2` + launcher，**没写 `/dev/wmtWifi`** → wlan_gen2 的 DBGLOG 是 `pr_debug`（`kalPrint`）所以 dmesg 里一条 wlan 日志都没有 → 表现就是「wlan0 不出现」。已修：拆成两个服务 —— `v168-wmt.service`（`v168-wmt-up.sh`：modprobe → loader → modprobe wlan_gen2 → `exec wmtctl launcher`）+ **`v168-wifi.service`**（`v168-wifi-up.sh`：等 `/dev/wmtWifi` → `wmtctl wifi on` 重试 → 等 `/sys/class/net/wlan0` 并打印结果）。另：`do_connectivity_driver_init: do common driver init failed, ret:-1` 是 `conn_drv_init.c:58` 的 **BT 分支**（`do_bluetooth_drv_init` 返回 -1），不影响 WiFi。
7. **PMIC 确认**：按 `WMT-PMIC(stub)` 日志对照原机 LDO 上电序列，确认 bootloader 是否留开 vcn18/vcn33；必要时补 pwrap+MT6328。
