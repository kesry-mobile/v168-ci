# 2 · 原机 boot.img 拆包分析

- 对象：`android/boot.img`（V168 原机 boot 分区，Android 6 / MT6737T）
- 日期：2026-12-16
- 产物：`artifacts/boot/`（header、内核、dtb、反编译 dts、ramdisk 清单与 fstab）
- 工具：`tools/bootimg.py`（解包/打包，已用 `pack` 回环校验：重打包与原镜像前 7688192 字节完全一致）、`tools/dtb2dts.py`（dtb→dts，纯 Python；本机无 dtc/gcc，暂未用 dtc 交叉校验）

## 1. 结论摘要

| 项 | 结果 |
| --- | --- |
| 镜像格式 | Android boot image **v0**，页大小 2048，有效段 7688192 字节（约 7.3 MiB；分区 16 MiB，其后为 0 填充） |
| 内核 | ARM **32 位 zImage**，内部 gzip 压缩（偏移 16943），解压后 14215912 字节，版本 `Linux version 3.18.19 (server@droi) (gcc version 4.8 (GCC)) #1 SMP PREEMPT Mon Sep 11 18:59:11 CST 2017` |
| 设备树 | 追加在 zImage 末尾（偏移 6215720，大小 69560，FDT v17）；反编译后：`model = "MT6735"`、`compatible = "mediatek,MT6735"`，是**整机定制 dts**（含该机 reserved-memory、显示、存储节点） |
| ramdisk | gzip（偏移 0，1399897 字节），解压为 cpio newc（59 个文件 + TRAILER，共 60 条；2315688 字节），含 `fstab.mt6735` |
| 布局 | `kernel_addr=0x40008000`、`ramdisk_addr=0x44000000`、`tags_addr=0x4e000000`、cmdline `bootopt=64S3,32N2,32N2` —— 标准 32 位布局 |

## 2. Android 头（v0）逐字段

| 字段 | 值 | 说明 |
| --- | --- | --- |
| magic | `ANDROID!` | v0 |
| kernel_size / kernel_addr | 6285280 / `0x40008000` | zImage 段 |
| ramdisk_size / ramdisk_addr | 1399897 / `0x44000000` | ramdisk 段 |
| second_size / second_addr | 0 / `0x40f00000` | 无 second 段 |
| tags_addr | `0x4e000000` | ATAG/DTB 传递地址 |
| page_size | 2048 | 各段 2 KiB 对齐 |
| header_version / os_version | 0 / 0 | 无 v1/v2 的 recovery_dtbo/dtb 字段 |
| name | `1505127327` | mkbootimg 生成时间戳 |
| id | 32 字节：`6f1557e5412ce037197709bd2de337f40fc09c63` + 12 字节 0 | 前 20 字节应是 SHA1 摘要，但用现有段数据算出的摘要与它不符，疑被 MTK 打包流程改写 |
| cmdline | `bootopt=64S3,32N2,32N2` | 32 位内核（第三段 `32N2`） |
| extra_cmdline | 全零 | 未使用 |

段偏移：kernel `2048`、ramdisk `6287360`（= 2048 + align(6285280, 2048)）、second `7688192`。
注意细节：段起点按 page 对齐，不能直接 `页大小 + 段长度` 累计——ramdisk 起点比“kernel 结束”晚 32 字节（6287360 vs 6287328），第一版探测险些看错。

## 3. 内核

- 格式：ARM zImage（偏移 0x24 处 `0x016f2818`；0x2c 处 `0x005ed828 = 6215720`，正好是追加 dtb 的起点）。
- 压缩：gzip 流起于偏移 16943，解压得 14215912 字节 arm32 `Image`（前 8 字节 `8e4600eb 00900fe1`），解压消耗 6198720 字节。
- 版本：`3.18.19`，构建者 `server@droi`，gcc 4.8，构建时间 2017-09-11 —— 与 `tee1.img` 的 ATF 构建时间（Sep 11 2017 18:58）只差一分钟，属同一套出厂固件。
- 产物：`artifacts/boot/kernel.zImage`（原始段）；解压后的 `Image` 未入库（可复现，见 README）。

## 4. 设备树

追加 dtb：偏移 6215720、69560 字节、FDT v17（last_comp 16）。反编译命令：

```bash
python3 tools/dtb2dts.py artifacts/boot/dtb/dtb0.dtb -o artifacts/boot/dtb/dtb0.dts
# 本机 python3 不在 PATH 时，用 /workspace/default/.tools/python/bin/python3
```

关键节点（完整 dts 见 `artifacts/boot/dtb/dtb0.dts`，2944 行）：

| 节点 | 内容 |
| --- | --- |
| `/` | `model = "MT6735"`、`compatible = "mediatek,MT6735"`、`#address-cells = <2>`、`#size-cells = <2>` |
| `/chosen/bootargs` | `console=tty0 console=ttyMT0,921600n1 root=/dev/ram initrd=0x44000000,0x300000 loglevel=8 androidboot.hardware=mt6735` |
| `/memory@40000000` | `reg = <0x0 0x40000000 0x0 0x80000000>`（2 GiB 物理内存基址 `0x40000000`） |
| reserved-memory | ATF `0x43000000`+0x30000、ram_console `0x43f00000`+0x10000、pstore `0x43f10000`+0xe0000、minirdump `0x43ff0000`+0x10000、modem（ccci_md1）等 |
| `/psci` | `compatible = "arm,psci"`（3.18 老式 PSCI 描述，非 `arm,psci-1.0`） |
| `/cpus` | 4 核，`enable-method = "spin-table"` |
| `/mtk-msdc.0` | eMMC 控制器 `11230000.msdc0`，`compatible = "mediatek,mt6735-mmc"`，另有 msdc1（SD） |
| lcm_mode / disp_* / keypad | `lcm_mode`、`disp_*` 属性、`keypad@10003000` 等 MTK 私有节点 |

值得注意：dts 里没有主线的 `arm,psci-1.0`、`cpu-idle-states` 等标准描述，外设几乎全是 MTK 私有 compatible —— 主线移植时需要重写 dtsi，不能直接沿用此 dts。

### 4.1 保留内存（reserved-memory）对照（2026-12-17）

核对用了两份材料：

1. **原机静态 DTB**（`artifacts/boot/dtb/dtb0.dts`，从原机 boot.img 的追加 dtb 反编译）；
2. **运行中的 `/proc/device-tree`**（用户从实机打包：`android/device-tree.tar.gz`）。
   这份是 LK 跑起来、往 DT 里补过运行时信息之后的活树，比静态 DTB 更完整。

结论：**静态 DTB 有 7 个保留内存节点，活树有 9 个**——多出来的两个
`reserve-memory-dram_r0_dummy_read` / `reserve-memory-dram_r1_dummy_read` 是 LK 的
dummy-read 模块（`platform/mt6735/mt_dummy_read.c`）**运行时加进去的**，静态 DTB 里没有；
我们之前只看了静态 DTB，所以漏了它们。现在 `v168.dts` 已补齐 9 个节点。

| 节点（活树） | compatible | no-map | 我们 `v168.dts` |
| --- | --- | --- | --- |
| `atf-reserved-memory@43000000`（192 KiB，`0x43000000`） | `mediatek,mt6735/mt6735m/mt6753-atf-reserved-memory` | 有 | `&atf_mem` 补 3 个 compatible |
| `ram_console-reserved-memory@43f00000`（64 KiB） | `mediatek,ram_console` | 无 | 补 compatible、无 no-map |
| `pstore-reserved-memory@43f10000`（896 KiB） | `mediatek,pstore` | 无 | 补 compatible、无 no-map |
| `minirdump-reserved-memory@43ff0000`（64 KiB） | `mediatek,minirdump` | 无 | 补 compatible、无 no-map |
| `reserve-memory-ccci_md1`（48.06 MiB，32 MiB 对齐） | `mediatek,reserve-memory-ccci_md1` | 有 | 补 compatible；`alloc-ranges` 用 2 GiB 范围 |
| `reserve-memory-ccci_md3`（11 MiB，32 MiB 对齐） | `mediatek,reserve-memory-ccci_md3` | 有 | 补 compatible；`alloc-ranges` 用 2 GiB 范围 |
| `consys-reserve-memory`（1 MiB，2 MiB 对齐） | `mediatek,consys-reserve-memory` | 有 | 已有（consys 驱动靠它取 `gConEmiPhyBase`） |
| **`reserve-memory-dram_r0_dummy_read`**（4 KiB，4 KiB 对齐） | `reserve-memory-dram_r0_dummy_read` | 无 | **新增**：`alloc-ranges = <0x40000000 0x40000000>` |
| **`reserve-memory-dram_r1_dummy_read`**（4 KiB，4 KiB 对齐） | `reserve-memory-dram_r1_dummy_read` | 无 | **新增**：`alloc-ranges = <0x80000000 0x3f330000>` |

活树里 `memory@40000000` 还带着 LK/preloader 运行时塞进去的属性：
`mblock_info`、`orig_dram_info`、`lca_reserved_mem`、`tee_reserved_mem`、`flash_part_number`。
这些是 vendor 内核用来解析内存布局/品质的运行时数据，**静态 DTB 里没有、也不该写进主线 DTS**
（主线不消费它们）。其中 `tee_reserved_mem` 指向 DRAM 高端的 TEE 保留区（约 `0xbffc0000` 附近），
本机跑的是 ATF 而非 TrustKernel TEE，主线不需要这块；以后如果要把 TEE 跑起来再处理。

另外活树 `chosen/bootargs` 里有几个有用信息（对 LK/面板有用）：
`lcm=1-nt35521_dsi_6735_H`（**确认面板是 NT35521**，原机 LK 也是这个名字）、
`fps=5935`、`vram=13172736`（12.56 MiB）、`printk.disable_uart=1`、
`bootopt=64S3,32N2,32N2`（原厂 32 位布局）。

### 4.2 DTS 主线化约定（2026-12-17）

写进内核的 DTS 按上游习惯整理，不直接把「魔法值」散落在 board 文件里：

1. **能用 dt-bindings 宏的，一律用宏**：`GIC_SPI`/`GIC_PPI` + `IRQ_TYPE_*`、
   `CLK_*`（`mediatek,mt6735-{topckgen,pericfg,infracfg}.h`）、
   `MT6735_PERI_RST0_*`、`MT6735_POWER_DOMAIN_*`、`GPIO_ACTIVE_*`、`PHY_TYPE_USB2`。
2. **SoC 级地址/内存布局放 SoC dtsi**：ATF、ram_console、pstore、minirdump、CCCI
   md1/md3、consys、`dram_r0/r1_dummy_read` 这些由 MT6735 启动链（preloader+LK）
   决定的保留内存，统一放在 `mt6735.dtsi` 的 `reserved-memory`；board 文件不再出现
   这些地址，只放板级差异（UART/MMC/USB/WDT 等）。
3. **PSCI 用主线 compatible**：`compatible = "arm,psci-1.0", "arm,psci-0.2"` +
   `method = "smc"`，不再写 `cpu_suspend/off/on = <0x8400000x>` 这类裸函数号。
   依据：`arm,psci.yaml` 规定 PSCI 0.2/1.0 节点只需要 `method`，那三个属性是
   0.1（无法查询版本）专用；内核 `drivers/firmware/psci/psci.c` 对 0.2/1.0 的
   处理都是 `psci_0_2_init() → psci_probe()`，由 `PSCI_VERSION`（运行时 SMC）
   探测固件版本后再装函数表，所以列 1.0+0.2 两个 compatible 安全、不需要为
   这个改动单独上机测试。唯一会失败的情况是 ATF 只报 PSCI 0.1（内核会打印
   `Conflicting PSCI version detected` 并返回错误）——MT6735 的 ATF 是 0.2/1.0，
   基本不会踩到；真遇到就回退成 legacy `arm,psci` + 保留 `cpu_*` 属性排查。
   上机确认点（bring-up 顺带覆盖）：dmesg 出现 `PSCIvX.Y detected in firmware.`、
   `SMP: Brought up 4 CPUs`，reboot/poweroff 正常。
4. **vendor 节点保留兼容性但注明来源**：`mediatek,ram_console`、`mediatek,pstore`、
   `reserve-memory-ccci_*`、`mediatek,mt6735-atf-reserved-memory` 等目前没有主线
   binding，DTS 里保留 compatible 是为了以后移植 vendor 驱动；等上游收编时再按
   新 binding 改写（例如 ccci 的 `size/alignment/alloc-ranges` 改成
   `reg`/`shared-dma-pool`、pstore 改成 `ramoops`）。
5. **注释写依据**：每个非通用节点/属性旁边注明来自原机静态 DTB、实机
   `/proc/device-tree` 还是 vendor 源码，避免下次把「原机值」当成主线约定。

## 5. ramdisk 与分区表

- gzip 压缩，解压后 cpio newc 59 个文件 + TRAILER（含 `.backup/.magisk` 等痕迹 → 该机历史上被 Magisk root 过）。
- `fstab.mt6735` 给出的可操作分区（by-name）：`system / userdata / cache / protect1 / protect2 / nvdata / nvram / proinfo / lk / para / boot / recovery / logo / expdb / secro / seccfg / tee1 / tee2`，另有 exfat 的 sdcard0/sdcard1 与 usbotg。
- 对照 `android/` 现有备份：缺 `system`、`userdata`、`cache`、`recovery`、`logo`、`expdb`、`metadata`、`preloader` 等（前两类体积大，preloader 未见备份）。

## 6. 对移植的影响

1. **原机是 32 位 zImage 布局**：bootopt 第三段 `32N2`，`kernel_addr=0x40008000`（原厂 Android/内核都是 32 位）。但 SoC 是 64 位（A53），主线目标改为 **arm64 + 64 位 boot.img 布局**（`0x40080000`、`64N2`），由 `lk_64.bin` 引导；见 `docs/3-64bit-chain.md`。
2. **整机定制 dts，不是 EVB**：主线没有 mt6735/mt6737 的 dtsi；本机 dts 的 reserved-memory、显示、存储节点是适配起点，但 compatible 全为 MTK 私有，需按主线 binding 重写。
3. **内存布局可参考**：DDR 基址 `0x40000000`，ATF 保留区 `0x43000000`+192 KiB 等——做主线 dts 的 `reserved-memory` 时可对齐。
4. **8 MiB 镜像留有余量**：原 boot 有效段 7688192 字节（约 7.3 MiB；分区 16 MiB），arm64 `Image.gz-dtb` 有机会塞入；后续做 64 位实验时可先量尺寸。
5. **打包脚本必须按 page 对齐**：`tools/bootimg.py` 已处理，并通过回环校验。

## 7. 待办

- 在有 dtc 的环境用 `dtc -I dtb -O dts` 交叉校验本仓库的 `dtb0.dts`（当前是自研反编译器）。
- 解析 ramdisk 内的 `init.rc`/`init.mt6735.rc`，确认启动服务与挂载流程（需要时再做）。
- 64 位实验前：确认刷写通路（`fastboot boot` **可用**；Android 系统已损坏，见 `docs/1-lk-boot-64bit.md` 与 `docs/3-64bit-chain.md`）。

## 打包脚本可信度验证（`bootimg-check` 工作流，2026-12-19）

为了排除「boot.img 打包脚本的问题」，新增 `.github/workflows/bootimg-check.yml`：

1. **黄金回环**：用 `artifacts/boot/`（原机 `android/boot.img` 的解包件）重打包，
   结果必须与原机 `android/boot.img` 的前 7,688,192 字节**逐字节一致**
   （sha256 `38870e76625706529cbfc0b3e1b1c826ce700e40e332be6fcd4b7cae30478ce3`；
   原机 dump 是 16 MiB 分区，后面全是 0 填充）。
2. **AOSP mkbootimg 交叉校验**：同样输入分别用 `tools/bootimg.py` 和 AOSP 官方
   `mkbootimg.py`（LineageOS 镜像 `lineage-22.2`）打包，比较头部字段（除 `id`，
   以及 `second_size=0` 时的 `second_addr`）和 kernel/ramdisk 段字节，必须一致。

结果：run `50336932950` **通过**（黄金回环一致、头部字段一致、kernel/ramdisk 段一致）
→ `tools/bootimg.py` 打包没有问题。
