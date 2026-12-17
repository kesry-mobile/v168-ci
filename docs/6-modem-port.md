# 6. Modem（CCCI/ECCCI）移植

> 状态（2026-12-17）：**S0（编译接入）完成，CI 已绿** —— kernel `202e35c51`，run `50074324673` 构建成功（Image 23.2 MiB、boot.img 12,931,072 B）。用户决定**优先处理 LK**，modem 后续 S1（上电/探针）暂缓；代码保留在树内、`v168_bringup_defconfig` 里 `CONFIG_MTK_CCCI_DEVICES=y` 可编译。
> 原厂 3.18 `eccci` + `ccci_util`（mt6735 平台）已导入内核并接入构建
> （kernel `551a83bee`），BSP 头文件替身、平台钩子、DTS 节点、bringup defconfig
> 都已就位；首次编译 run `50014756786`。

## 0. 一句话结论

V168 的 modem 是 MT6735/MT6737T 的 **MD1（LTE）**，走 **CLDMA + CCIF**，DT 节点是
`/soc/mdcldma@1000A000`（实机 `/proc/device-tree` 已确认）。原厂 3.18 的 ECCCI 驱动
约 3 万行，依赖一堆 MTK BSP（EMI MPU、PMIC、PBM、SCP 时钟、内存布局库）。
移植路线：**搬原厂 eccci/ccci_util → 给 BSP 头文件/函数做替身 → 关掉主线没有的特性 →
用实机 DT 事实补 DTS**，再用 CI 编译逼出 4.x→7.3.9 的 API 漂移。

## 1. 实机事实（来源：`android/device-tree.tar.gz` 解包 + 原机静态 DTB + LK 字符串）

### 1.1 DT 节点

`/soc/mdcldma@1000A000`（原机静态 DTB 与实机活树一致）：

| 属性 | 值 |
| --- | --- |
| `compatible` | `mediatek,mdcldma` |
| `reg` | 6 个 4 KiB 窗口：`0x1000a000`、`0x1000b000`、`0x1021a000`、`0x1021b000`、`0x1020a000`、`0x1020b000` |
| `interrupts` | `GIC_SPI 145` 高电平、`GIC_SPI 140` 低电平、`GIC_SPI 221` 下降沿 |
| `mediatek,md_id` | `0`（MD1） |
| `mediatek,cldma_capability` | `6` |
| `mediatek,md_smem_size` | `0x10000`（64 KiB） |
| `clocks` / `clock-names` | `<&… 1>` / `"scp-sys-md1-main"`（vendor 时钟，主线**没有** provider） |
| `pinctrl-names` | `default`、`vsram_output_low`、`vsram_output_high`、`RFIC0_01_mode`、`RFIC0_04_mode`（主线没有 pinctrl 驱动） |

`/soc/ccci_off`：`compatible = "mediatek,ccci_off"`（关机/重启时给 modem 下电）。

### 1.2 保留内存（已在 `mt6735.dtsi` 里）

- `reserve-memory-ccci_md1`：`size 0x3010000`（48.06 MiB）、`alignment 0x2000000`（32 MiB）、
  `alloc-ranges <0x40000000 0x80000000>`、`no-map`、`compatible = "mediatek,reserve-memory-ccci_md1"`；
- `reserve-memory-ccci_md3`：`0xb00000`（11 MiB，C2K 用，V168 不用，保留）；
- `consys-reserve-memory`：WMT 用（不属 modem）。

原厂 `ccci_util` 用 `RESERVEDMEM_OF_DECLARE(..., "mediatek,reserve-memory-ccci_md1", ...)`
解析这块内存，所以 compatible 必须留着（之前 §4.1 已补上）。

### 1.3 `/chosen`

实机活树 `/chosen` 里**只有** `atag,mdinfo`（12 字节），**没有** `ccci,modem_info_v2` /
`ccci,modem_info`。原厂 mt6735 的 `ccci_util_lib_fo.c` 会先找 v2、再找 v1，都没有就
打印 `using v0!!!` 返回 -1。LK 二进制里有 `atag,mdinfo` 字符串，没有 `md1img` 字符串
——LK 在 MT6735 上是把 modem 信息以 `atag,mdinfo` 交给内核，**modem 镜像本身由 LK 加载**
（不是内核），具体加载状态要上机看 `/sys/kernel/ccci/lk_md`。

## 2. 源码来源

| 来源 | 说明 |
| --- | --- |
| `temp/mtk-lcm`（`LCM-MTK/android_kernel_mediatek_mt6735`，cm-14.1，3.18） | 原厂 `drivers/misc/mediatek/eccci`（64 文件，含 `mt6735/` 平台目录）与 `ccci_util`（16 文件，含 `mt6735/ccci_off.c`），合计约 3 万行；用 `git archive` 导出（部分克隆 blob:none） |
| `/workspace/test/edk2-mt6771`（MT6771 6.18 移植，`docs/modem-port.md`） | 同族驱动的 4.14→6.18 API 漂移清单、stub 思路、用户态 `ccci_mdinit` 设计；只作参考，MT6771 的代码结构（fsm/hif/port/udp 分层）与 mt6735 的 3.18 扁平结构不同，不能直接套 |

## 3. S0：已经做的适配

1. **导入**：`drivers/misc/mediatek/eccci/`、`drivers/misc/mediatek/ccci_util/`；
2. **BSP 头文件替身**：`drivers/misc/mediatek/ccci_include/`（23 个）：
   - 原厂原样搬入（只做最小修补）：`mt-plat/mt_ccci_common.h`（`asm/io.h`→`linux/io.h`、去掉
     `asm/setup.h`）、`mt-plat/mt_boot_common.h`、`mt-plat/sync_write.h`、`mt-plat/hw_watchpoint.h`、
     `mt-plat/mtk_rtc.h`、`mt-plat/mtk_meminfo.h`、`mt-plat/mtk_memcfg.h`、`conn_md_exp.h`、
     `ccmni.h`（`wakelock.h`→`pm_wakeup.h`，`struct wake_lock`→`struct wakeup_source *`）；
   - 最小声明替身：`env.h`、`aee.h`、`upmu_common.h`（含低电量/电量通知枚举与
     `pmic_config_interface`）、`mt_boot.h`、`mt_lpae.h`、`battery_common.h`、`mtk_ram_console.h`、
     `mach/emi_mpu.h`（含 `SET_ACCESS_PERMISSON` 宏与 `NO_PROTECTION`/`FORBIDDEN` 等）、
     `mach/mt_clkmgr.h`、`mach/mt_pbm.h`（`enum pbm_kicker`/`enum md_id`、`kicker_pbm_by_md`、
     `init_md_section_level`）、`mach/mt_spm_sleep.h`、`mach/sync_write.h`、`mach/upmu_common.h`、
     `mach/mt6605.h`、`mach/mt_boot.h`、`mt_clkbuf_ctl.h`、`mt_spm_sleep.h`、`mtk_vcorefs_manager.h`、
     `pmic_api_buck.h`、`sec_export.h`、`sec_osal.h`、`memory/mediatek/emi.h`、`soc/oppo/mmkey_log.h`；
3. **平台钩子实现**：`eccci/ccci_platform_stubs.c`——`get_boot_mode()` 返回 `NORMAL_BOOT`
   （V168 没有 META/ADVMETA/factory 模式）、`aed_md_exception_api()` 只打日志、
   `emi_mpu_set_region_protection()` 空操作（EMI MPU 由 preloader/LK 配好）、
   `kicker_pbm_by_md()`/`init_md_section_level()`/低电量通知/`pmic_config_interface()`/
   时钟缓冲/hw_watchpoint 均为空操作或失败返回；
4. **平台适配（vendor 代码本身）**：`mt6735/cldma_platform.c` 拿不到 pinctrl / `scp-sys-md1-main`
   时钟时不再让 probe 失败（改成置 NULL 继续，后续 `clk_prepare_enable(NULL)` 安全、
   pinctrl 调用都有 NULL 检查）；`ccci_util/mt6735/ccci_off.c` 同理；
5. **构建接入**：`eccci/Kconfig`（`MTK_ECCCI_DRIVER`/`CLDMA`/`CCIF`/`C2K`/`UT`）、
   `ccci_util/Kconfig`（`MTK_CCCI_DEVICES`、`MTK_MD1_SUPPORT` 默认 5、`MD1_SIZE`、
   `MD1_SMEM_SIZE`、`MTK_MD3_SUPPORT`、`MTK_C2K_LTE_MODE`）、两个 `Makefile`，
   挂进 `drivers/misc/mediatek/{Kconfig,Makefile}`；
6. **DTS（主线化）**：`mt6735.dtsi` 的 `soc` 里加 `mdcldma@1000a000`（中断用 `GIC_SPI`/
   `IRQ_TYPE_*` 宏；`clocks`/`pinctrl-*` 不写——主线没有 provider，driver 侧已改成可缺失）
   和 `ccci_off`；
7. **defconfig**：**只改 `v168_bringup_defconfig`**（`v168_defconfig` 保持原样）：
   `CONFIG_MTK_CCCI_DEVICES=y`、`CONFIG_MTK_ECCCI_DRIVER=y`、`CONFIG_MTK_ECCCI_CLDMA=y`、
   `CONFIG_MTK_MD1_SUPPORT=5`、`CONFIG_MD1_SIZE=0x5000000`、`CONFIG_MD1_SMEM_SIZE=0x200000`。

## 4. 阶段计划

| 阶段 | 目标 | 验证 |
| --- | --- | --- |
| S0 | 编译/链接通过（含 DTC） | CI kernel job 成功；`System.map`/`Image` 里有 ccci 符号与字符串（`ccci_monitor`、`ttyC0`、`md1` 等） |
| S1 | probe 成功 | 上机：`/sys/kernel/ccci/*` 出现、`/dev/ccci_monitor`、`/dev/ttyC0`、`/dev/ccmni*`；dmesg 有 `[ccci...]` 行 |
| S2 | 用户态启动 modem | 写/移植 `mdinit`（参考 MT6771 的 `Tools/a3-ccci-mdinit`），`/sys/kernel/ccci/boot` 从 `md1:0` 变启动态 |
| S3 | 数据通路 | ccmni netdev 能收发；AT 通道 `/dev/ttyC0` 可用 |


## 6. S0 编译迭代记录

原厂 3.18 代码在 7.3.9 上的 API 漂移（按 CI 报错逐项修）：

| 原厂写法（3.18） | 7.3.9 写法 | 备注 |
| --- | --- | --- |
| `#include <linux/wakelock.h>` + `struct wake_lock` + `wake_lock_init/timeout` | `linux/pm_wakeup.h` + `struct wakeup_source *` + `wakeup_source_register` + `__pm_wakeup_event(ws, ms)` | 6 处；字段改成指针，超时参数从 jiffies 换成毫秒 |
| `struct timeval` + `do_gettimeofday()` | `struct timespec64` + `ktime_get_real_ts64()` | 另加 `linux/timekeeping.h`；`tv_usec`→`tv_nsec/1000` |
| `rtc_time_to_tm()` | `rtc_time64_to_tm()` | 加 `linux/rtc.h` |
| `init_timer()` + `.function/.data` | `timer_setup(t, cb, 0)` + 回调改 `struct timer_list *` + `timer_container_of()` | 4 处（CLDMA 队列/HS1 轮询/流量监控/状态轮询）；`del_timer`→`timer_delete` |
| `hrtimer_init()` + `.function` | `hrtimer_setup(t, fn, clk, mode)` | port_smem |
| `class_create(THIS_MODULE, name)` | `class_create(name)` | |
| `kobj_type.default_attrs` | `default_groups` + `attribute_group` | ccci_core / ccci_util_lib_sys |
| `proc_create(..., &file_operations)` | `struct proc_ops` + `__poll_t` | ccci_dump / ccci_log |
| `vma->vm_flags \|= VM_IO` | `vm_flags_set(vma, VM_IO)` | |
| `ioremap_nocache()` | `ioremap()` | 30+ 处 |
| `gpio_set_debounce()` | `gpiod_set_debounce(gpio_to_desc(gpio), ms)` | |
| `strncpy()` | `strscpy()` | 7.3.9 已删掉 strncpy |
| `asm/setup.h`、`asm/memblock.h` | 删除 include | arm64 没这些头 |
| `platform_driver.remove` 返回 int | 返回 void | `ccci_modem_remove`、`ccci_off_remove` |
| `local_clock()` 缺头 | 补 `linux/sched/clock.h` | port_proxy.h 等 |
| `mtk_rtc.h` 的 `do{}while(0)` 宏在表达式里 | 改 `(0)` | 原厂 `#ifndef CONFIG_MTK_RTC` 分支的宏只能在语句用 |

WMT 的连带影响：`wmt_idc.h` 在 `CFG_WMT_LTE_COEX_HANDLING=1` 时 `#include <conn_md_exp.h>`，
之前靠 ccache 命中没暴露；现在给 WMT 在 `drivers/misc/mediatek/compat/conn_md_exp.h` 放了
最小替身（`ipc_ilm_t`、`CONN_MD_BRIDGE_OPS`、IPC 消息号、`AP_MOD_WMT`/`MD_MOD_EL1` 等模块 ID，
`mtk_conn_md_bridge_*` 为 no-op 内联函数）。

编译迭代（每次都是 CI 冷编译逼出来的）：

| run | kernel commit | 结果 |
| --- | --- | --- |
| 50014756786 | 551a83bee | 失败：WMT 缺 `conn_md_exp.h` |
| 50016615644 | b9b46ddc6 | 失败：`IPC_L4C_MSG_ID_BEGIN` 未定义、`asm/memblock.h`、`strncpy`、`local_clock` |
| 50018017375 | 20f5e1dbc | 失败：`strncpy`（7.3.9 已删除）、`mtk_rtc.h` 宏、`AP_MOD_WMT`/`MD_MOD_EL1` |
| 50019457976 | 38694883e | 失败：`ccci_private_log.c` 缺 `sched/clock.h`（local_clock） |
| 50020811397 | 7f8557865 | 失败：`ccci_off.c` void 函数里 `return 0` |
| 50022155953 | 43934e1d5 | 失败：`in_irq()` 已删除（→`in_hardirq()`）、`skb->tstamp.tv64` 字段已删除（→`ktime_to_ns`/`ns_to_ktime`） |
| 50023480090 | 0baa13618 | 失败：`__gpio_get_value`（→`gpio_get_value`）、`CLK_BUF_SWCTRL_STATUS_T` 未定义 |
| 50024871504 | df22e080c | 失败：`kill_proc_info` 已删除（→`kill_pid_info`+`find_get_pid`） |
| 50025864252 | 0f9ff974c | 失败：`kill_pid_info` 第 2 参数要 `struct kernel_siginfo`（→改声明） |
| 50027216463 | b067497e8 | 失败：`No rule to make target 'eccci/ccci_platform.o'`——平台对象在 `mt6735/` 子目录，Makefile 错写成顶层 `ccci-y`（已改成 `obj-$(CONFIG_MTK_ECCCI_DRIVER) += mt6735/` 并重写 `mt6735/Makefile`） |
| 50062403928 | a8b066318 | 失败：`register_syscore_ops` 已删除、`syscore_ops.suspend/resume` 多 `void *data` 参数（已适配：`register_syscore(struct syscore *)` + 回调加参数） |
| 50063916919 | 4c7223ef1 | 失败：`SET_ACCESS_PERMISSON` 是 8 参数版（`CONFIG_ARCH_MT6735`），stub 写成了 4 参数 |
| 50065200828 | 4e1994d5b | 失败：`cldma_platform.c` 缺 `<linux/pinctrl/consumer.h>`、`clk_buf_ctrl_lock` 未定义（stub 加 `DEFINE_MUTEX`） |
| 50066681261 | 4c72f388e | 失败：链接 `multiple definition of emi_mpu_set_region_protection`（WMT 的 `compat/wmt_compat_stubs.c` 已有同名 no-op，去掉 ccci 里的重复定义） |
| 50068177554 | dc3397978 | 失败：链接期未定义符号 `IMM_GetOneChannelValue`、`IMM_get_adc_channel_num`、`get_max_DRAM_size`、`get_phys_offset`、`mt_irq_dump_status`、`ccmni_ops`（已补 stub / 占位 `ccmni_ops`） |
| 50069696037 | 685118175 | 失败：链接期 `vmlinux.lds.S` 断言 `Unexpected GOT/PLT entries detected` / `run-time procedure linkages` —— 原厂 `__weak` 函数在 arm64 PIE 链接下生成 PLT |
| 50071154775 | 2f25b5d05 | 失败：去掉 `__weak` 后 `ccci_util_dummy.c` 与 eccci/`ccci_platform_stubs.c` 的 9 个函数重复定义 |
| 50072740576 | ad7cab371 | 失败：`ccci_util_dummy.c` 只保留无强定义的占位后仍报 GOT/PLT —— 真正来源是 **未定义的弱符号** `ccci_get_plat_ft_inf`（`ccci_util_lib_sys.c`）和 `mt_power_off`（`mtk_rtc.h` 弱声明） |
| **50074324673** | **202e35c51** | **成功** ✅ `Image` 24,345,088 B（23.2 MiB，仍 < 28 MiB 解压窗口）、`Image.gz` 9,921,150 B、`v168.dtb` 12,834 B、`boot.img` 12,931,072 B sha256 `f09f22a5980cbbf3ef42e9420e9556ee7e20e87c85143efc4d43cf483c165728` |

## 5. 已知风险 / 待确认

- **modem 镜像加载**：MT6735 是 LK 加载 md1img（内核不加载）；要确认 V168 的 LK 是否真的加载了、
  加载到哪块保留内存，以及 `atag,mdinfo` 的字段含义（原厂 `parse_meta_boot_arguments` 会解析它）；
  若 LK 没加载，需要另想加载途径（内核侧 `ccci_util_lib_load_img.c` 是给新平台用的，无分区读取代码）。
- **MD1_SUPPORT=5（lwg）** 取自原厂 MT6737M 参考配置 `fih6737m_65_n1_defconfig`，V168 实际能力
  要用 `atag,mdinfo` 或上机验证确认；配错会导致 modem 内存尺寸/模式不对。
- **EMI MPU / PMIC / PBM / 时钟 / SCP** 都是替身：vendor 侧 modem 上电依赖这些（尤其 PMIC
  LDO/VSF、时钟门控、EMI MPU 区域保护）。替身能编译通过不代表上电成功；S1 上机若卡在
  `ccci_md_power_on`，优先查这几项（对照 `v168-ci/docs/5-wmt-port.md` 里 WMT 的 PMIC LDO 情况）。
- **SCP IPI**：`FEATURE_SCP_CCCI_SUPPORT` 在 mt6735 的 `ccci_config.h` 里未定义，本次不涉及。
- **C2K/MD3**：`CONFIG_MTK_ECCCI_C2K` 关闭，`modem_ccif_c2k.c`/`ccif_c2k_platform.c` 不编。
