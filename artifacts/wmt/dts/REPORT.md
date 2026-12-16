# V168 WMT/STP/BTIF/WiFi/GPS 硬件梳理与主线 DTS 草案

> 范围：MT6737T/MT6735（CONSYS_6735）+ MT6627 RF/FM die 的 WiFi / BT / GPS / FM 及
> WMT/STP 公共接口。只读分析，未修改 kernel 仓库；DTS 草案在 `temp/wmt-dts/`。
>
> **重要更新（分析期间 kernel 分支发生了变化）**：任务开始时 kernel 里没有 WMT/STP/BTIF
> 驱动；分析过程中 `v168-7.3.9` 新增了
> - `296a25219 connectivity: 搬入原厂 MTK WMT/STP/BT/GPS/WLAN(gen2)/BTIF 全套驱动并接入主线构建（首版，待适配）`
> - `ce852ae92 connectivity: Kconfig 的 ---help--- 改成主线要求的 help`
> - `6fca867e1 connectivity: 加 compat 兼容层（timeval/do_gettimeofday/class_create/set_fs 等）；btif 与 timer 按主线 API 适配`
>
> 当前 HEAD 为 `6fca867e1`，工作区 clean。compat 改动只涉及 API 兼容（不涉及 DT）。
> 我 diff 了 `mtk_wcn_consys_hw.c`、`wmt_plat_alps.c`、`wmt_gpio.c`、`wmt_detect.c`、
> `wmt_conf.c`、`wlan/gen2/.../ahb.c`、`gps/gps.c` 与 `temp/mtk-lcm`，**内容完全一致**。
> 因此本报告的「主线现状」分为：
> 1) 主线内核基线能力（clk/pmdomain/uart/pinctrl/PMIC/MMC 等）；
> 2) 已搬入但待适配的原厂驱动（DT 期望仍按原厂 3.18 代码）。
> 下面的 DTS 草案按**已搬入驱动实际会读的属性**来写，并标出与主线原生表示的冲突点。

---

## 0. 结论速览

- **不是「MT6627 是外部 SDIO combo」**。V168 的 WiFi/BT/GPS 数字基带在 SoC 的 **CONSYS**
  里（vendor `CONSYS_6735` / `WMT_CHIP_TYPE_SOC`）；MT6627 是外挂的 RF/FM die（WMT 通过
  STP 读 A-die chipid 0x6627，FM 固件是 `mt6627_fm_v*.bin`）。原机 `WMT_SOC.cfg` 和
  `WIFI_RAM_CODE_6735` 也证明走 SOC 路径。
- **WiFi = AHB**，不是 SDIO。`wifi@180f0000`（`mediatek,wifi`，IRQ GIC_SPI 226，时钟
  `wifi-dma` = APDMA 门控），AHB PDMA 在 `0x11000080`，配套硬编码 `0x18070000` /
  `0x18090000`。gen2 的 `MTK_WCN_HIF_SDIO=0`，只编了 AHB HIF；原机内核二进制里有
  `HifAhbProbe`/`HifAhbPltmProbe`/`PDMA>`，没有 `HIF-SDIO`。
- **BT = STP over BTIF（DMA）**，不是 STP-UART。`btif@1100c000`（IRQ SPI 90，时钟
  `btifc`+`apdmac`），TX DMA `0x11000880`（IRQ 113），RX DMA `0x11000900`（IRQ 114）。
  原机 `6620_launcher` 的 SOC 分支把默认 STP mode 设为 **3 = BTIF**；原机内核二进制里
  只有 `STP-BTIF` 的字符串/符号，没有 `STP-UART`/`STP-SDIO`/`stp_uart`/`stp_sdio`。
- **GPS = STP over BTIF**（GPS_TASK_INDX，`/dev/stpgps`），不是独立 UART。`gps` 节点只是
  控制/sysfs 平台驱动，没有 reg/irq/clocks；GPS 数据面仍走 BTIF。GPS LNA 是 **GPIO61**
  （原机 DTB `0x3d00`），通过 consys 的 pinctrl 状态 `gps_lna_state_init/oh/ol` 控制。
- **UART1/UART2 不参与 WMT**。原机 DTB 把 uart1/uart2 都设成 okay，`init.project.rc` 有
  「/dev/ttyMT2 for Connectivity BT/FM/GPS usage」的通用注释，但那是模板；V168 的
  SOC 路径默认 BTIF。uart0 是调试控制台。
- **MSDC3 不是 WiFi 数据通路**。原机 DTB 把 msdc3 配成 4-bit / 50MHz / non-removable /
  SDIO，但原厂 WLAN gen2 没有 SDIO HIF，WMT STP 也走 BTIF；msdc3 很可能是外部 combo
  变体/遗留配置。主线保持 disabled（另外 mtk-sd 也还没有 MT6735 SoC 数据）。
- **电源没有 combo 的 enable/reset GPIO**。原机 DTS 没有 `mediatek,connectivity-combo`
  节点；CONSYS_6735 不编 `MTK_WCN_COMBO_CHIP_SUPPORT`，`wmt_gpio`/`wmt_detect` 的
  platform 驱动不会 probe。上电靠 MT6328 的 4 路 LDO（vcn18/vcn28/vcn33_bt/vcn33_wifi）
  + AP_RGU 的 CONN CPU 软复位（`toprgu+0x18` bit12，key `0x88<<24`）+ SPM 的
  `CONN_PWR_CON`（`0x10006280`）。复位不是 GPIO。
- **主线已有**：`CLK_PERI_APDMA`、`CLK_PERI_BTIF`、`CLK_PERI_MSDC30_3`、`CLK_PERI_UART1/2`、
  `CLK_INFRA_CONNMCU_BUS`、`MT6735_POWER_DOMAIN_CONN`（SPM `0x280`、`0x60c`/`0x610`、
  TOPAXI protect bit2/8 都在主线 pmdomain 驱动里）、8250-mtk uart、toprgu reset 控制器。
- **主线缺**：MT6735 pwrap + MT6328 regulator/PMIC API；pinctrl-mt6735 + pinfunc；
  mtk-sd 的 MT6735 数据；以及已搬入 WMT 驱动的若干适配点（见 §4）。
- **DTS 草案**：`temp/wmt-dts/v168-wmt.dtsi` + `v168.dts.patch`；集成方式是在 `v168.dts`
  **末尾** `#include "v168-wmt.dtsi"`（原因见 §3）。

---

## 1. 硬件拓扑与映射表

### 1.1 芯片拓扑

```
MT6737T/MT6735 SoC
 ├─ CONSYS (数字 WiFi/BT/GPS 基带, vendor CONSYS_6735)
 │   ├─ CONN_MCU_CONFIG  0x18070000  (chip id +0x08, ACR +0x110, CPUPCR +0x160)
 │   ├─ AP_MCU TX/RX desc 0x18090000 (WiFi AHB 用, 硬编码)
 │   ├─ WiFi AHB HIF     0x180F0000  (0x5c, IRQ 226)  ── AP DMA 0x11000080
 │   ├─ BTIF             0x1100C000  (IRQ 90) ── BTIF TX/RX DMA 0x11000880/0x11000900
 │   ├─ CONN_PERI/TOP_CR 0x18000000  (btcvsd、GCE conn_peri_base 引用)
 │   └─ CONN_TOP_CR/AFE  0x18080000 (btcvsd; AFE 写入在驱动里是 #if 0)
 ├─ AP_RGU (toprgu)     0x10212000  (+0x18 bit12 CONN CPU SW reset)
 ├─ INFRACFG_AO         0x10000000  (+0x220/+0x228 TOPAXI prot, +0x320 EMI map,
 │                                    +0x700 AP2CONN OSC EN)
 ├─ SPM                  0x10006000  (+0x0 PWRON_CONFG_EN, +0x280 CONN_PWR_CON,
 │                                    +0x60c/+0x610 PWR_STATUS)
 ├─ PWRAP/PMIC           0x10001000  → MT6328: vcn18/vcn28/vcn33_bt/vcn33_wifi
 └─ 外挂 MT6627 RF/FM die（A-die 0x6627；FM 固件 mt6627_fm_*；FM 走 STP + I2S/PCM）
```

> 原机 DTS 的 `consys` `reg` 第 2 项 `0x10000000 0x2000` 在 binding 里叫
> `TOPCKGEN_BASE`，但**实际是 infracfg_ao**：驱动用到的偏移是 `+0x220/+0x228`
> （TOPAXI protect）、`+0x320`（EMI mapping）、`+0x700`（AP2CONN OSC EN），都在
> `0x10000000..0x10000fff` 内。主线 topckgen 在 `0x10210000`，两者不是一回事。

### 1.2 映射表（功能 → 总线/GPIO/IRQ/时钟/电源 → 主线现状 → 缺口 → 建议）

| 功能 | 总线/接口 | 地址 / IRQ / GPIO | 时钟 / 复位 | 电源 | 原机证据 | 主线现状 | 缺口 / 建议 |
|---|---|---|---|---|---|---|---|
| CONSYS 控制/上电 | SoC 内部（AHB/SPM/RGU） | 0x18070000 / 0x10212000 / 0x10000000 / 0x10006000；IRQ BGF **227 (0xe3)**、WDT **225 (0xe1)** | vendor `conn`=SCP_SYS_CONN、`bus`=INFRA_CONNMCU_BUS；复位 `toprgu+0x18` bit12 | vcn18/vcn28/vcn33_bt/vcn33_wifi；SPM 0x280；EMI map infracfg 0x320 | dtb0.dts:2050-2065；binding `mediatek-consys.txt`；`mtk_wcn_consys_hw.c` | 时钟/电源域/toprgu 都有；WMT 驱动已搬入（待适配）；**无 PMIC/pwrap** | 见 §4 P0：PMIC、conn 时钟 shim、pinctrl、驱动适配 |
| WiFi | **AHB HIF**（非 SDIO） | HIF 0x180F0000；APDMA 0x11000080；CONN_MCU 0x18070000；AP_MCU 0x18090000；IRQ **226 (0xe2)** | `wifi-dma` = PERI_APDMA（vendor 13 / 主线 12） | vcn33_wifi；CONN 电源域 | dtb0.dts:2067-2072；`wlan/gen2/.../ahb.c`；`hif.h`；`hif_pdma.h` | 主线无 WiFi 驱动；搬入 gen2 AHB；cfg80211 已在 defconfig | 需要 PMIC、固件 `WIFI_RAM_CODE_6735`、实机验证 AHB/PDMA；`CONFIG_ARCH_MT6735` 未定义导致 SRAM size 选项错（见 §4） |
| BT | **STP over BTIF（DMA）** | BTIF 0x1100C000 IRQ **90 (0x5a)**；TX DMA 0x11000880 IRQ **113 (0x71)**；RX DMA 0x11000900 IRQ **114 (0x72)** | `btifc` = PERI_BTIF；`apdmac` = PERI_APDMA | vcn33_bt；CONN 域 | dtb0.dts:1724-1729, 1504-1513；`btif/*`；`6620_launcher` 默认 mode 3 | 主线无 BTIF/STP；搬入 btif + WMT；`CONFIG_MTK_BTIF=y` | 需要 WMT/STP 适配、BT HCI/用户态（`/dev/stpbt`）、固件；不是 UART |
| GPS | **STP over BTIF**（不是 UART） | `gps` 节点无 reg/irq；GPS LNA **GPIO61**（pinctrl 状态） | 无独立时钟；走 BTIF | vcn18（+ FM 的 vcn28） | dtb0.dts:2277-2278, 1053-1078；`gps/gps.c`；`wmt_plat_alps.c:688` | 搬入 gps/gps_emi；无 pinctrl-mt6735 | 需要 GPS LNA pinmux（或驱动改为可选）、`/dev/stpgps`、MNL 用户态；`MTK_GPS_EMI` 见 §4 |
| FM | STP + I2S/PCM（MT6627） | 无独立节点；固件 `mt6627_fm_*` | STP/BTIF；I2S | vcn28（co-clock 时 FM 控制） | dtb0.dts 无 FM 节点；`fmradio/`；`WMT_SOC.cfg` | 搬入 fmradio 目录但 defconfig 未开 `CONFIG_MTK_FMRADIO` | 不在本次范围；需要 FM 用户态 + I2S/pinctrl |
| AP DMA | AHB | 0x11000000（原机 `dma@11000000`，IRQ 114） | PERI_APDMA | — | dtb0.dts:1500-1503（`dma@11000000`） | 主线无 APDMA 驱动 | WiFi PDMA 硬编码 0x11000080；BTIF 用 btif_tx/rx；建议以后写 APDMA 驱动时再建节点，注意 IRQ 114 与 btif_rx 共享 |
| PMIC / LDO | PWRAP | pwrap 0x10001000（原机 IRQ 0xa3）；MT6328 | — | vcn18 1.8V、vcn28 2.8V、vcn33_bt/wifi 3.3–3.6V | dtb0.dts:278-281, 2299+, 2384-2416, 2564-2570 | `mt6397-core` 有 `mediatek,mt6328` MFD；**无 mt6735 pwrap、无 mt6328 regulator、pwrap slave 表无 mt6328** | P0：pwrap-mt6735 + MT6328 regulator，或先 stub PMIC API；fixed-regulator 只是占位 |
| UART0 | 8250 | 0x11002000；IRQ 91；控制台 | UART_SEL + UART0 | — | dtb0.dts:1540+；v168.dts 已启用 | 8250-mtk 已支持；v168.dts 已 okay | 无（调试控制台） |
| UART1 | 8250 | 0x11003000；IRQ 92 + DMA 105/106；RX GPIO76 / TX GPIO77 | UART_SEL + UART1 | — | dtb0.dts:1556-1572, 651-686 | 节点在 mt6735.dtsi，disabled；无 pinctrl | 不参与 WMT；只有改 STP-UART 才需要（且要 pinctrl） |
| UART2 | 8250 | 0x11004000；IRQ 93 + DMA 107/108；RX GPIO57 / TX GPIO58 | UART_SEL + UART2 | — | dtb0.dts:1573-1590, 687-700 | 节点在 mt6735.dtsi，disabled；无 pinctrl | 同上；`/dev/ttyMT2` 是通用模板，不是 V168 WMT 通路 |
| MSDC3 / SDIO | MMC/SDIO | 0x11260000；IRQ 82；4-bit/50MHz/non-removable | PERI_MSDC30_3 | — | dtb0.dts:72-86（host_function=2 SDIO，无 pinctrl） | 主线节点 disabled；mtk-sd 无 MT6735 SoC 数据 | **不是 WiFi 通路**；保持 disabled；若确认是 SDIO WiFi 再补 mtk-sd + pinmux |
| btcvsd | 音频 | 0x18000000/0x18080000/0x10000000；IRQ **228 (0xe4)** | — | — | dtb0.dts:2044-2048 | 无驱动 | BT SCO CVSD 音频，P2；与 WMT 无关 |
| GCE conn_peri_base | GCE | `gce@10217000` 里 `conn_peri_base = <0x18000000 0x7 0xffff0000>` | — | — | dtb0.dts:1385 | 无 GCE 驱动 | 只是 GCE 的 CONN_PERI 地址表（domain 7，0x18000000）；不是 WMT 资源 |
| reserved-memory | — | `consys-reserve-memory`：1MiB / align 2MiB / no-map | — | — | dtb0.dts:181-186（**原机有 compatible**）；v168.dts:81-86（**漏了 compatible**） | v168.dts 节点已有但缺 compatible；原机 DTB 有 | 必须补 `mediatek,consys-reserve-memory`，否则 `gConEmiPhyBase=0`，WMT 拒绝上电 |
| pinctrl | — | GPIO61 GPS LNA；UART1/2；MSDC3 | — | — | dtb0.dts:466+, 1053-1078, 651-700 | `pio` 节点有，**无 pinctrl-mt6735 驱动/pinfunc** | P1：从社区树搬 pinctrl-mt6735；否则 GPS LNA/UART/MSDC 引脚不能 mux |

### 1.3 中断号（GIC SPI，原机 DTS 的 `<0 N 8>` 中 8 = LEVEL_LOW）

| 中断 | 原机 DTS | GIC SPI | 用途 | 驱动是否使用 |
|---|---|---|---|---|
| BGF_EINT | 0xe3 | 227 | CONSYS→AP 的 BT/WiFi/GPS 唤醒/事件 | `wmt_plat_alps.c:499` 用 `interrupts[0]` |
| WDT_EINT | 0xe1 | 225 | CONNSYS watchdog | cm-14.1 驱动未用（binding/原机 DTS 保留） |
| WiFi | 0xe2 | 226 | AHB HIF 中断 | `ahb.c:536` 用 `interrupts[0]` |
| BTIF | 0x5a | 90 | BTIF 主中断 | `btif_plat.c:198` |
| BTIF TX DMA | 0x71 | 113 | TX DMA | `btif_dma_plat.c:194` |
| BTIF RX DMA | 0x72 | 114 | RX DMA | `btif_dma_plat.c:165` |
| APDMA | 0x72 | 114 | 原机 `dma@11000000` | 无驱动；与 btif_rx 同号 |
| btcvsd | 0xe4 | 228 | BT SCO 音频 | 无驱动 |
| UART1 | 0x5c | 92（+105/106 DMA） | — | 8250-mtk（若启用） |
| UART2 | 0x5d | 93（+107/108 DMA） | — | 8250-mtk（若启用） |
| MSDC3 | 0x52 | 82 | — | mtk-sd（无 MT6735 数据） |
| toprgu | 0x80 | 128 | 看门狗 | mtk_wdt（主线用 LEVEL_LOW；原机是 flag 2） |

### 1.4 CONSYS 上电/复位关键寄存器（原厂 `mtk_wcn_consys_hw_reg_ctrl()`）

原厂顺序（`mtk_wcn_consys_hw.c:340-700`）：

1. **PMIC**：vcn18 置 1.8V 并 enable；`pmic_set_register_value(PMIC_RG_VCN18_ON_CTRL, 0)`；
   co-clock 时 vcn28 不使能（由 FM 控制），非 co-clock 时 vcn28 2.8V + `PMIC_RG_VCN28_ON_CTRL`；
   之后 BT/WiFi 分别由 `wmt_plat_func_ctrl()` 调 `mtk_wcn_consys_hw_bt_paldo_ctrl()` /
   `wifi_paldo_ctrl()` 开 vcn33_bt / vcn33_wifi 并写 `PMIC_RG_VCN33_ON_CTRL_BT/WIFI`。
2. **AP_RGU**：`0x10212018 |= (1<<12) | (0x88<<24)` 先 assert CONN CPU 软复位。
3. **SPM**：`0x10006000 = 0x0b160001`（`PWRON_CONFG_EN`）。
4. **CONN 电源域**：vendor 用 `clk_prepare_enable(clk_scp_conn_main)`（SCP_SYS_CONN）和
   `clk_prepare_enable(clk_infra_conn_main)`（INFRA_CONNMCU_BUS）；主线对应
   `MT6735_POWER_DOMAIN_CONN` + `CLK_INFRA_CONNMCU_BUS`。
5. **TOPAXI protect**：`infracfg + 0x220` 清 bit2/bit8，轮询 `+0x228`；
   **EMI mapping**：`infracfg + 0x320 |= ((gConEmiPhyBase & 0xFFF00000)>>20) | 0x1000`。
6. **CONN MCU**：轮询 `0x18070008` 直到 chip id 为 `0x0321/0x0335/0x0337`；
   `0x18070110 |= BIT(18)`（MBIST ACR）。
7. **释放复位**：`0x10212018` 清 bit12，仍带 key `0x88<<24`。
8. 下电时反向：先关 `CLK_INFRA_CONNMCU_BUS`，再走 SPM/ISO/复位/时钟门控，最后关 vcn18。

> 主线 `mt6735-pm-domains.h` 的 CONN 域已经覆盖了 SPM `0x280`、`0x60c`/`0x610`、
> `MT6735_TOP_AXI_PROT_EN_CONN = BIT(2)|BIT(8)`；但 **SPM+0x0 的 `PWRON_CONFG_EN=0x0b160001`
> 和 infracfg+0x320 的 EMI mapping 不在 genpd 里**，新驱动/原厂驱动仍需自己写。
> `CONSYS_AP2CONN_OSC_EN` 只在 force-assert debug pin 里用，DT 模式偏移是 `0x700`，
> 硬编码模式是 `0x1800`，两处不一致（低优先级，见 §5）。

---

## 2. 原厂驱动期望的 DT 接口（源码逐条核对）

> 以下以 `temp/mtk-lcm`（= kernel 296a25219 搬入的同一份代码）为准；行号对应
> `drivers/misc/mediatek/connectivity/...` 或 `drivers/misc/mediatek/btif/...`。

### 2.1 `consys`（`mediatek,mt6735-consys`）

| 属性 | 原厂期望 | 源码依据 | V168 原机 DTS | 备注 |
|---|---|---|---|---|
| compatible | `"mediatek,mt6735-consys"` | `mtk_wcn_consys_hw.c:100-102`（`apwmt_of_ids`）、`:1124`（`of_find_compatible_node`）、`wmt_plat_alps.c:497`（BGF irq） | 同 | 平台驱动 `mtk_wmt_dev_drv` 的 of_match |
| reg | 4 项，顺序 `CONN_MCU_CONFIG_BASE`、`AP_RGU_BASE`、`TOPCKGEN_BASE`、`SPM_BASE` | `mtk_wcn_consys_hw.c:1124-1134`（`of_iomap(node,0..3)`）；binding 文档 | `<0x18070000 0x200 0x10212000 0x100 0x10000000 0x2000 0x10006000 0x1000>` | 第 3 项实际是 infracfg_ao |
| interrupts | index0 = BGF_EINT（227, level low），index1 = WDT_EINT（225, level low） | `wmt_plat_alps.c:499`（`irq_of_parse_and_map(node,0)`）+ `:501-505` 读 flag；binding 注释 | `<0 0xe3 8 0 0xe1 8>` | 驱动只用 index0 |
| clocks / clock-names | `"conn"` = SCP_SYS_CONN（scpsys），`"bus"` = INFRA_CONNMCU_BUS（infrasys） | `mtk_wcn_consys_hw.c:287-303`（`devm_clk_get("conn")`/`("bus")`）；binding | `<0x11 0x3 0x17 0xb>` | 主线没有 SCP_SYS_CONN 时钟；见 §4 |
| supplies | `vcn18-supply`、`vcn28-supply`、`vcn33_bt-supply`、`vcn33_wifi-supply` | `mtk_wcn_consys_hw.c:306-317`（`regulator_get`） | 4 个 LDO phandle | 主线无 PMIC；用 fixed-regulator 占位 |
| pinctrl | `pinctrl-names = "default","gps_lna_state_init","gps_lna_state_oh","gps_lna_state_ol"` | `mtk_wcn_consys_hw.c:322-328`（`devm_pinctrl_get`）；`wmt_plat_alps.c:688-735`（lookup/select） | 同（GPIO61） | 主线无 pinctrl-mt6735；见 §4 |
| 其他 | 无（`connectivity-combo` 不参与 CONSYS） | `common_detect/Makefile` 对 `CONSYS_%` 只定义 `MTK_WCN_SOC_CHIP_SUPPORT`，不定义 `MTK_WCN_COMBO_CHIP_SUPPORT` | 原机 DTS 无 `connectivity-combo` | 不要加 combo GPIO 节点 |

### 2.2 `wifi`（`mediatek,wifi`）

| 属性 | 原厂期望 | 源码依据 | V168 原机 DTS | 备注 |
|---|---|---|---|---|
| compatible | `"mediatek,wifi"`（gen2 AHB） | `wlan/gen2/os/linux/hif/ahb/ahb.c:184-186`（`apwifi_of_ids`）、`:534/:575`（`glBusSetIrq`） | `"mediatek,wifi"` | **原机内核二进制字符串是 `"mediatek,WIFI"`（大写）**，见 §5 |
| reg | `0x180F0000 0x5c` | 原机 DTS；`hif.h:175`（`HIF_DRV_BASE 0x180F0000`） | `<0x180f0000 0x5c>` | 驱动实际硬编码；未用 DT reg |
| interrupts | index0 = WiFi IRQ（226, level low） | `ahb.c:534-546`（`irq_of_parse_and_map(node,0)` + 读 flag） | `<0 0xe2 8>` | 与 `interrupts` 第 3 cell 触发方式 |
| clocks / clock-names | `"wifi-dma"` = PERI_APDMA | `ahb.c:357-360`（`devm_clk_get("wifi-dma")`）；`ahb_pdma.c:197,399-403`（enable/disable） | `<0x2 0xd>`（vendor PERI_APDMA=13） | 主线 `CLK_PERI_APDMA`（12） |
| 其他 | 无；AHB 配套地址硬编码 | `hif.h:68,74,175-176`：CONN_MCU 0x18070000、AP_MCU 0x18090000、HIF 0x180F0000；`hif_pdma.h:49`：AP_DMA_HIF_BASE 0x11000080 | — | 新驱动应把这些放进 reg/reg-names |

### 2.3 `btif` / `btif_tx` / `btif_rx`

| 节点 | 属性 | 原厂期望 | 源码依据 | V168 原机 DTS |
|---|---|---|---|---|
| `btif@1100c000` | compatible | `"mediatek,btif"` | `btif/common/mtk_btif.c:198-199`；`btif_plat.c:196` | 同 |
| | reg | `0x1100c000 0x1000` | `btif_plat.c:200`（`of_iomap(node,0)`） | 同 |
| | interrupts | index0 = GIC_SPI 90（0x5a），level low | `btif_plat.c:198`（`irq_of_parse_and_map(node,0)`） | `<0 0x5a 8>` |
| | clocks | `"btifc"` = PERI_BTIF，`"apdmac"` = PERI_APDMA | `btif_plat.c:264-292`（`devm_clk_get`） | `<0x2 0x17 0x2 0xd>` |
| `btif_tx@11000880` | compatible / reg / irq | `"mediatek,btif_tx"` / `0x11000880 0x80` / GIC_SPI 113（0x71） | `btif_dma_plat.c:192-218` | 同 |
| `btif_rx@11000900` | compatible / reg / irq | `"mediatek,btif_rx"` / `0x11000900 0x80` / GIC_SPI 114（0x72） | `btif_dma_plat.c:163-190` | 同；与 `dma@11000000` IRQ 114 同号 |

### 2.4 `gps` / `gps_emi`

| 节点 | 属性 | 原厂期望 | 源码依据 | V168 原机 DTS |
|---|---|---|---|---|
| `gps` | compatible | 原机：`"mediatek,mt3326-gps"`；cm-14.1 驱动：`"mediatek,gps"` | `gps/gps.c:1100-1102`（`apgps_of_ids`）；原机内核字符串 `"mediatek,mt3326-gps"` | `"mediatek,mt3326-gps"` |
| | reg/irq/clocks | 无 | `gps/gps.c`（纯 platform driver + sysfs） | 无 |
| `gps_emi` | compatible | `"mediatek,gps_emi-v1"` | `gps/gps_emi.c:329-330` | 原机 DTS **没有**；原机内核二进制也没有 gps_emi |
| | 资源 | 无 reg/irq；用 `gConEmiPhyBase + 1MiB`、`/system/etc/firmware/MNL.bin` | `gps_emi.c:77-88, 128-130` | 需要 2MiB consys 预留；当前只有 1MiB |

### 2.5 `mediatek,connectivity-combo`（不需要）

`common_detect/wmt_gpio.c:244` 从 `"mediatek,connectivity-combo"` 节点读 18 个
`gpio_*` 属性（`gpio_combo_ldo_en_pin`、`gpio_combo_pmuv28_en_pin`、
`gpio_combo_pmu_en_pin`、`gpio_combo_rst_pin`、`gpio_combo_bgf_eint_pin`、
`gpio_wifi_eint_pin`、`gpio_all_eint_pin`、`gpio_combo_urxd_pin`、`gpio_combo_utxd_pin`、
`gpio_pcm_daiclk_pin`、`gpio_pcm_daipcmin_pin`、`gpio_pcm_daipcmout_pin`、
`gpio_pcm_daisync_pin`、`gpio_combo_i2s_ck_pin`、`gpio_combo_i2s_ws_pin`、
`gpio_combo_i2s_dat_pin`、`gpio_gps_sync_pin`、`gpio_gps_lna_pin`），并查
`gpio_*_pull_dis` / `gpio_*_in_pulldown` 等 pinctrl 状态。但：

- 原机 DTS 没有这个节点；
- `common_detect/Makefile` 对 `CONSYS_%` 只定义 `MTK_WCN_SOC_CHIP_SUPPORT`，
  `wmt_detect_probe` / `wmt_detect_match` 在 `#ifdef MTK_WCN_COMBO_CHIP_SUPPORT` 里，
  **CONSYS_6735 不编译这个 platform driver**；
- mt6735 的 `wmt_plat_alps.c` 不使用 `gpio_ctrl_info`（GPS LNA 走 pinctrl，BGF 走 GIC）。

所以 **不要给 V168 加 `connectivity-combo` 节点**；加了反而会让驱动走外部 combo 的
GPIO 上电/复位路径，和 CONSYS 的 PMIC/RGU 上电冲突。

### 2.6 固件 / 配置 / 用户态路径（不是 DT，但缺了就跑不起来）

| 文件/节点 | 路径 | 谁读 | 备注 |
|---|---|---|---|
| WMT SOC 配置 | `/vendor/firmware/WMT_SOC.cfg` | `wmt_conf.c:432-490`（`CUST_CFG_WMT_PREFIX "/vendor/firmware/"` + `WMT_SOC.cfg`） | 原机文件在 `/etc/firmware/WMT_SOC.cfg`（内容：`coex_wmt_ant_mode=1`、`wmt_gps_lna_pin=0`、`wmt_gps_lna_enable=0`、`co_clock_flag=1`） |
| WiFi RAM code | `/vendor/firmware/WIFI_RAM_CODE_6735` 或 `/etc/firmware/...` | `wlan/gen2/os/linux/gl_kal.c:162-190, 413`；`gl_init.c:2358` | 原机 `/etc/firmware/WIFI_RAM_CODE_6735` |
| WiFi 配置 | `/etc/firmware/wifi.cfg`、`/vendor/firmware/wifi_fw.cfg` | `fwcfg.h:47-48`；`gl_init.c:2358` | 可选 |
| GPS MNL | `/system/etc/firmware/MNL.bin` | `gps_emi.c:130` | 仅 gps_emi 需要；原机没有 gps_emi 节点 |
| FM 固件 | `/etc/firmware/mt6627/mt6627_fm_v*.bin` | `fmradio/` | 原机有 |
| 用户态 | `/system/bin/wmt_loader`、`/system/bin/6620_launcher`、`/dev/wmtdetect`、`/dev/wmtWifi`、`/dev/stpbt`、`/dev/stpgps` | init.project.rc；`wmt_detect.c`；`wmt_dev.c` | `wmt_loader` 先探测外部 combo，没有则取 SoC chipid（0x6735）并设 `persist.mtk.wcn.combo.chipid`；`6620_launcher` 的 SOC 分支默认 mode 3 (BTIF)。**没有 wmt_loader 时 `g_chip_type` 是 INVALID，`wmt_conf_read_file()` 会因 cfg 名为空失败。** |

---

## 3. 主线 DTS 草案

### 3.1 文件与集成

| 文件 | 用途 |
|---|---|
| `temp/wmt-dts/v168-wmt.dtsi` | WMT/STP/BTIF/WiFi/GPS 节点、fixed-regulator 占位、conn 时钟 shim、reserved-memory compatible |
| `temp/wmt-dts/v168.dts.patch` | 在 `v168.dts` 末尾加 `#include "v168-wmt.dtsi"` 的一行补丁 |
| `temp/wmt-dts/REPORT.md` | 本文件 |

集成：

```diff
--- a/arch/arm64/boot/dts/mediatek/v168.dts
+++ b/arch/arm64/boot/dts/mediatek/v168.dts
@@ ... @@
  *  - WiFi/BT (MSDC3 / MT6625L combo): not supported by mainline, mmc3 stays
  *    disabled.
  */
+
+/* WMT/STP/BTIF/WiFi/GPS 草案；必须放在文件末尾（见 v168-wmt.dtsi 头部说明） */
+#include "v168-wmt.dtsi"
```

> **必须放在文件末尾**：`v168-wmt.dtsi` 用 `&{/reserved-memory/consys-reserve-memory}`
> 给 `v168.dts` 里已有的 consys 预留节点补 `compatible`。dtc 的 `&{/path}` 引用在
> 解析时立即解析（`scripts/dtc/dtc-parser.y` 的 `devicetree DT_PATH_REF nodedef` 分支），
> 被引用节点必须先出现。放末尾可同时保证 `/soc` 和 `/reserved-memory/...` 都已存在。
> 如果不想依赖 include 顺序，也可以直接在 `v168.dts` 的 `consys-reserve-memory` 里
> 手工加 `compatible = "mediatek,consys-reserve-memory";`，然后删掉 dtsi 里那个
> `&{/reserved-memory/...}` 块。

未做本地编译（按约束禁止本地编译）；建议在 CI 用 `make ARCH=arm64 dtbs` 或
`dtc -I dtb -O dts` 校验。本 dtsi 用到的标签/宏均已对照当前 `mt6735.dtsi` 和
`include/dt-bindings/{clock,power,interrupt-controller}/` 核对：
`infracfg`、`pericfg`、`spm`、`spm` 的 `#power-domain-cells = <1>`、
`CLK_INFRA_CONNMCU_BUS`、`CLK_PERI_APDMA`、`CLK_PERI_BTIF`、`MT6735_POWER_DOMAIN_CONN`、
`GIC_SPI`、`IRQ_TYPE_LEVEL_LOW`。

### 3.2 节点/属性说明与依据（对应 `v168-wmt.dtsi`）

1. **fixed-regulator 占位**（`vcn18`/`vcn28`/`vcn33_bt`/`vcn33_wifi`）
   - 依据：原机 DTS `ldo_vcn18/ldo_vcn28/ldo_vcn33_bt/ldo_vcn33_wifi` 的电压；
     `mtk_wmt_probe()` 的 `regulator_get("vcn18"/"vcn28"/"vcn33_bt"/"vcn33_wifi")`。
   - **只是占位**：没有 GPIO/PMIC 控制，不会真的开关 LDO；`regulator-always-on`
     表示「当作常开」。真正上电要等 pwrap + MT6328 regulator（或 bootloader 已开）。
   - 原机电压：vcn18 1.8V（ramp 44us）、vcn28 2.8V（264us）、vcn33_bt/wifi 3.3–3.6V（264us）。

2. **`conn_clk`（dummy fixed-clock）**
   - 依据：`mtk_wmt_probe()` 无条件 `devm_clk_get("conn")`；原厂 `conn` = SCP_SYS_CONN。
   - 主线没有这个时钟，等价物是 `power-domains = <&spm MT6735_POWER_DOMAIN_CONN>`。
   - 这个 dummy 只是让未改动的原厂驱动能 probe；驱动适配后应删掉 `conn_clk` 和
     `consys` 的 `"conn"` clocks 项，只保留 `power-domains` + `"bus"`。
   - 风险：原厂驱动还会自己写 SPM `0x280`/`0x60c`/`0x610` 和 AP_RGU，与 genpd 的
     CONN 域有重叠；bring-up 阶段可以共存，正式方案应让驱动只用 genpd。

3. **`&{/reserved-memory/consys-reserve-memory}`**
   - 依据：`mtk_wcn_consys_hw.c:1110-1115` 的
     `RESERVEDMEM_OF_DECLARE(reserve_memory_test, "mediatek,consys-reserve-memory", ...)`。
   - 原机节点 size 1MiB / alignment 2MiB / no-map，**原机 DTB 有 compatible**；主线
     `v168.dts` 的同一节点漏了 compatible，本草案按路径引用补上。
   - 没有它：`gConEmiPhyBase=0`，`mtk_wcn_consys_hw_pwr_on()` 直接返回 -1。

4. **`consys@18070000`**
   - 依据见 §2.1；`reg` 4 项、`interrupts` 2 项按原厂 `of_iomap`/`irq_of_parse_and_map`
     顺序；`clocks` 用 `conn_clk` + `CLK_INFRA_CONNMCU_BUS`；`power-domains` 用 CONN；
     4 个 supply 指向占位 regulator。
   - `reg-names` 用 `mcu/ap_rgu/topckgen/spm`（原厂不读，纯文档；`topckgen` 实际是 infracfg）。
   - 注意：`reg[1]/[2]/[3]` 与主线 `toprgu`/`infracfg`/`scpsys` 节点重叠，DT 允许，
     原厂 `of_iomap` 可以正常工作。

5. **`wifi@180f0000`**
   - 依据见 §2.2；compatible 用原机 DTB/源码的 `"mediatek,wifi"`（小写）。
   - `clocks = <&pericfg CLK_PERI_APDMA>` + `"wifi-dma"`；IRQ 226。
   - `reg` 只放 0x180f0000 0x5c（原机）；配套硬编码地址在注释里说明。

6. **`btif@1100c000` + `btif_tx@11000880` + `btif_rx@11000900`**
   - 依据见 §2.3；`btif` 的 clocks 两个都要，`btif_tx/rx` 的 reg/irq 是 BTIF DMA 驱动
     用 `of_find_compatible_node` 查的。

7. **`gps`**
   - compatible 同时写 `"mediatek,mt3326-gps"`（原机）和 `"mediatek,gps"`（搬入的
     `gps.c` 实际匹配）。无 reg/irq/clocks；数据面走 STP/BTIF。

8. **注释掉的内容**
   - `apdma: dma@11000000`：原机有，但主线无驱动，且 IRQ 114 与 `btif_rx` 同号；
     先不建节点，避免以后 APDMA 驱动与 btif_rx 抢 IRQ。WiFi PDMA 硬编码
     `0x11000080`，BTIF 用 btif_tx/rx，暂不需要该节点。
   - `gps_emi`：原机没有；需要 2MiB consys 预留 + MNL.bin；当前 1MiB，建议先关
     `CONFIG_MTK_GPS_EMI`。
   - UART1/2：不参与 WMT；不启用。
   - pinctrl：无 pinctrl-mt6735；不写 `pinctrl-*`（写了会让 consys probe
     `-EPROBE_DEFER` 永远等不到 pinctrl 设备）。原机 GPIO61 的 GPS LNA 状态和
     UART1/2 引脚在注释里保留。
   - MSDC3：保持 disabled。

### 3.3 和原机 DTS 的差异 / 修正

| 项 | 原机 DTB | 草案 | 原因 |
|---|---|---|---|
| consys-reserve-memory | 原机有 compatible；v168.dts 漏了 | 补 `mediatek,consys-reserve-memory` | 原厂 `RESERVEDMEM_OF_DECLARE` 需要；原机 DTB 本来就有 |
| consys pinctrl | default + 3 个 gps_lna 状态（GPIO61） | 暂不写 | 主线无 pinctrl-mt6735；驱动需先改可选 |
| consys clocks | `scpsys 3` + `infrasys 11` | `conn_clk` shim + `CLK_INFRA_CONNMCU_BUS` + `power-domains` | 主线无 SCP_SYS_CONN 时钟 |
| consys supplies | 4 个 MT6328 LDO | 4 个 fixed-regulator 占位 | 主线无 PMIC/pwrap |
| gps compatible | `mediatek,mt3326-gps` | 加 `mediatek,gps` 第二项 | 搬入的 `gps.c` 匹配 `mediatek,gps` |
| uart1/2 | okay | 保持 disabled | 不参与 WMT；无 pinctrl |
| mmc3 | okay（SDIO） | 保持 disabled | 不是 WiFi 通路；mtk-sd 无 MT6735 数据 |
| v168.dts TODO 注释 | 「WiFi/BT (MSDC3 / MT6625L combo)」 | 建议改为「WiFi=AHB、BT/GPS=BTIF、MT6627 是 RF/FM die；MSDC3 不是 WiFi 通路」 | 原注释不准确，见 §1/§5 |

---

## 4. 主线现状与缺口清单（按优先级）

### 4.1 已搬入的原厂驱动（需要知道的事实）

- 提交 `296a25219` 搬入了 `drivers/misc/mediatek/connectivity`（WMT/STP、wlan gen2、
  gps、fmradio、ant）和 `drivers/misc/mediatek/btif`，并改了 `v168_defconfig`；
  `6fca867e1` 加了 `drivers/misc/mediatek/compat` 兼容层（timeval/class_create/set_fs 等）。
  `v168_defconfig` 新增：
  `CONFIG_MTK_PLATFORM="mt6735"`、`CONFIG_MTK_BTIF=y`、`CONFIG_MTK_COMBO=y`、
  `CONFIG_MTK_COMBO_CHIP_CONSYS_6735=y`、`CONFIG_MTK_COMBO_COMM_UART/SDIO=y`、
  `CONFIG_MTK_COMBO_BT/GPS/WIFI=y`、`CONFIG_MTK_GPS_SUPPORT/GPS/GPS_EMI=y`、
  `CONFIG_CFG80211=y`。
- 搬入的 DT 相关源码与 `temp/mtk-lcm` 完全一致；所以 §2 的接口就是它实际读的。
- `CONFIG_MTK_COMBO_COMM_UART/SDIO` 虽然开着，但 `common_main/linux/Makefile` 无条件
  编 `stp_uart.o`/`stp_sdio.o`；CONSYS 实际走 BTIF（`stp_btif.o`，`CONFIG_MTK_BTIF=y`）。
- `CONFIG_MTK_GPS_EMI=y` 与原机不符（原机内核无 gps_emi）；见 §4.2。

### 4.2 P0（不做就无法 probe / 上电 / 跑通）

1. **PMIC：MT6735 pwrap + MT6328 regulator，或 PMIC API 兼容 stub**
   - 主线 `drivers/misc/mediatek/connectivity/common/common_main/mt6735/mtk_wcn_consys_hw.c`
     在 `CONSYS_PMIC_CTRL_ENABLE=1` 下**无条件**调用
     `pmic_set_register_value(PMIC_RG_VCN18_ON_CTRL, ...)`、
     `pmic_set_register_value(PMIC_RG_VCN28_ON_CTRL, ...)`、
     `pmic_set_register_value(PMIC_RG_VCN33_ON_CTRL_BT/WIFI, ...)`、
     `hwPowerOn(MT6328_POWER_LDO_*)/hwPowerDown(...)`、
     `mt6325_upmu_set_rg_vcn33_on_ctrl(...)`。
   - 当前 kernel 树里只有 `drivers/misc/mediatek/include/mt-plat/upmu_common.h` 的声明和
     `mt6735/include/mach/upmu_hw.h` 的宏，**没有实现**（`grep` 整个 `drivers/` 只有
     connectivity 里的调用）。不补会链接失败/无法上电。
   - 主线 PMIC 侧：`drivers/mfd/mt6397-core.c` 已有 `mediatek,mt6328` MFD，并创建
     `of_compatible = "mediatek,mt6328-regulator"` 的 cell；但
     - `drivers/regulator/mt6397-regulator.c` 只匹配 `"mediatek,mt6397-regulator"`，
       **没有 mt6328 的 regulator 驱动**；
     - `drivers/soc/mediatek/mtk-pmic-wrap.c` 的 `of_pwrap_match_tbl[]` **没有 mt6735**，
       `of_slave_match_tbl[]` **没有 mt6328**；
     - 主线 `mt6735.dtsi` 也没有 pwrap 节点。
   - 建议：先把 PMIC API 做成可编译的 stub（返回成功/只打日志），并在 bootloader 已把
     vcn18/vcn28/vcn33_* 打开的前提下验证 WMT；同时另开任务补 pwrap-mt6735 +
     mt6328 regulator。**fixed-regulator 占位不能代替真正的 LDO 开关。**
   - 另外：`mtk_wcn_consys_hw_reg_ctrl()` 里的 `emi_mpu_set_region_protection()` 在
     `#if defined(CONFIG_ARCH_MT6735)` 里；主线没定义 `CONFIG_ARCH_MT6735`，所以这段被
     编译成 `WMT_PLAT_WARN_FUNC("not define platform config")`，不会链接报错，但 EMI MPU
     保护没设（安全/共存问题，bring-up 可后置）。

2. **WMT 驱动适配点（不修则 probe/上电失败）**
   - **`conn` 时钟**：`mtk_wmt_probe()` 的 `devm_clk_get("conn")` 失败会 `return PTR_ERR()`；
     且后续 `clk_prepare_enable(clk_scp_conn_main)` 对 ERR_PTR 会解引用。
     方案 A：用草案里的 `conn_clk` dummy + `power-domains`；方案 B（推荐）：把驱动改成
     `devm_clk_get_optional("conn")`，只用 `power-domains`，并 guard
     `clk_prepare_enable()`；正式方案还应去掉驱动里手写的 SPM `0x280`/`0x60c`/`0x610`
     与 AP_RGU 复位，改用 genpd + reset 控制器（注意 toprgu CONN reset 位号问题，见 §5）。
   - **pinctrl**：`mtk_wmt_probe()` 的 `devm_pinctrl_get()` 在节点无 `pinctrl-0` 时返回
     `-ENODEV`（`pinctrl_dt_to_map()` 在 state 0 找不到 `pinctrl-0` 直接 `-ENODEV`），
     probe 会失败；`wmt_plat_gps_lna_ctrl()` 里 `pinctrl_lookup_state()` 失败返回
     `ERR_PTR(-ENODEV)`，但原厂代码用 `NULL ==` 判断，随后把 ERR_PTR 传给
     `pinctrl_select_state()`（会解引用 `state->settings`，可能 crash）；且
     `mtk_wcn_consys_hw_gpio_ctrl()` 会把 GPS LNA 的失败累加到上电返回值里。
     方案：在 pinctrl-mt6735 落地前，把 pinctrl 改成可选、lookup 用 `IS_ERR()`、
     GPS LNA 失败只告警不影响上电；pinctrl-mt6735 落地后再加 `pinctrl-0..3`。
   - **GPS compatible**：草案已同时写 `"mediatek,mt3326-gps", "mediatek,gps"`，无需改驱动。
   - **WiFi compatible**：草案用小写 `"mediatek,wifi"`（搬入的 `ahb.c` 匹配）；如果以后
     改用原机内核那版（大写 `"mediatek,WIFI"`）再相应改。
   - **固件路径**：搬入的驱动用 `filp_open` 读 `/vendor/firmware/WMT_SOC.cfg`、
     `/vendor/firmware/WIFI_RAM_CODE_6735`（或 `/etc/firmware/...`）、
     `/etc/firmware/wifi.cfg`；initramfs 里要按这些路径放文件（或改驱动路径）。
     原机文件在 `v168-ci/artifacts/wmt/firmware/`。
   - **wmt_loader**：搬入的 `connectivity/Makefile` 定义了
     `MTK_WCN_REMOVE_KERNEL_MODULE`，所以 `WMT_init()` 不是 `module_init`，而是由
     userspace 的 `COMBO_IOCTL_DO_MODULE_INIT` → `do_connectivity_driver_init()` →
     `do_common_drv_init()` 先 `wmt_detect_set_chip_type(chip_id)`，再
     `mtk_wcn_common_drv_init()` → `WMT_init()` → `wmt_lib_init()` 触发。没有它时
     `wmt_detect_get_chip_type()` 是 `INVALID`，`wmt_lib_init()` 不会读
     `WMT_SOC.cfg`、也不会调 `wmt_plat_soc_init()`（`mtk_wcn_consys_hw_init()` 不执行，
     `conn_reg` 全 0）。主线 initramfs 需要移植/实现一个最小 `wmt_loader`（或改驱动：
     默认 SOC 芯片类型 + 固定 WMT_SOC.cfg 路径 + 自动 init）。
   - **`gpio_ctrl_info` 未初始化**：CONSYS 下 `wmt_gpio_init()` 不会被调用
     （`MTK_WCN_COMBO_CHIP_SUPPORT` 未定义，`wmt_detect_probe` 不编译），
     `gpio_ctrl_info` 是零初始化而不是 `DEFAULT_PIN_ID`。如果 `wmt_loader` 调
     `COMBO_IOCTL_EXT_CHIP_PWR_ON` / `COMBO_IOCTL_EXT_CHIP_DETECT`，
     `wmt_detect_chip_pwr_on()` 会把 `gpio_num = 0` 当成有效引脚去驱动 GPIO0
     （`wmt_detect_read_ext_cmb_status()` 也会读 GPIO0）。原机内核结构相同，需要确认
     `wmt_loader` 的 SOC 流程是否走这些 ioctl；建议在 `wmt_gpio.c` 初始化时把全部
     `gpio_num` 设为 `DEFAULT_PIN_ID`，或让 SOC 路径跳过 ext-chip 电源/检测。
   - **`CONFIG_MTK_GPS_EMI=y`**：原机没有 gps_emi 节点/驱动；当前 consys 预留只有 1MiB，
     而 `gps_emi.c` 用 `gConEmiPhyBase + 1MiB`。建议先关 `CONFIG_MTK_GPS_EMI`；若要保留，
     把预留改 2MiB、加 `gps_emi` 节点，并提供 `MNL.bin`。
   - **`CONFIG_ARCH_MT6735` 未定义**：`wlan/gen2/Makefile` 用
     `ifeq ($(CONFIG_ARCH_MT6735), y)` 决定 `MTK_SRAM_SIZE_OPTION=1` 和
     `PLAT_OBJS += plat_priv.o`。主线没有这个 Kconfig，导致：
     - `CFG_SRAM_SIZE_OPTION=0`，`hif.h` 的 `AP_MCU_TC_INDEX_4_ADDR` 用 0x1E50
       而不是 MT6735 的 0x2848（WiFi PDMA descriptor 地址可能不对）；
     - `plat_priv.o` 不编（`kalBoostCpu` 有 weak 兜底，不链接报错，但 CPU boost 不生效）。
     建议在导入的 Kconfig/defconfig 里定义 `CONFIG_ARCH_MT6735=y`，或把 wlan Makefile
     改成用 `CONFIG_MTK_PLATFORM="mt6735"` 判断。
   - **BTIF/STP**：`btif` 驱动已搬入；`wmt_plat_alps.c` 的 BGF IRQ 用
     `irq_of_parse_and_map(node, 0)`（227），`request_irq` 用 DT flag（LEVEL_LOW）。
     需要确认 `wmt_plat_eirq_ctrl()` 的 `PIN_STA_INIT` 路径在 mainline 下能正常
     request/free（没有 pinctrl 依赖）。
   - **`WDT_EINT`（225）**：cm-14.1 驱动没注册；如果以后要做 coredump/WDT 再补。

3. **DT binding 文档**
   - 原厂 `temp/mtk-lcm/Documentation/devicetree/bindings/consys/mediatek-consys.txt`
     和 `mediatek-consys-memory-reserve.txt` 可直接搬入
     `Documentation/devicetree/bindings/`（按主线 YAML 风格重写更好）。
   - wifi/btif/gps 目前没有 binding；如果保留 vendor compatible，建议补 YAML。

### 4.3 P1（功能完整/可维护）

4. **pinctrl-mt6735 + mt6735 pinfunc 头文件**
   - 主线 `drivers/pinctrl/mediatek/` 没有 mt6735；`mt6735.dtsi` 只有 `pio` 节点。
   - 社区树（`temp/mt6735-dts/mt6735.dtsi` 引用的
     `<dt-bindings/pinctrl/mediatek,mt6735-pinctrl.h>`，以及 `mt6735-pinfunc.h`）
     有可参考实现；搬入后即可配：
     - consys 的 `gps_lna_state_init/oh/ol`（GPIO61）——GPS LNA；
     - uart1（GPIO76/77）、uart2（GPIO57/58）——如果要用 STP-UART；
     - msdc3 的 DAT0-3/CMD/CLK——如果确认 SDIO。
   - 没有 pinctrl 时：GPS LNA 不能控制（可能影响 GPS 灵敏度）；UART1/2 不能用；
     MSDC3 不能用；但 WiFi/BT 的 AHB/BTIF 数据通路本身不依赖 pinmux（内部总线）。
     这是「先不配 pinmux」的主要影响。

5. **mtk-sd 的 MT6735 SoC 数据**（`drivers/mmc/host/mtk-sd.c` 无 mt6735）
   - 只影响 MSDC0/1/2/3；WiFi 不走 SDIO，所以不是 WMT 的 P0。
   - 如果以后确认 MSDC3 是 SDIO WiFi，再补。

6. **MT6328 regulator 驱动**（见 P0 第 1 条）
   - `mt6397-core` 已创建 `mediatek,mt6328-regulator` cell，但 `mt6397-regulator.c`
     只匹配 `mediatek,mt6397-regulator`。可新增 `mt6328-regulator.c`（参考
     `mt6323-regulator.c` / `mt6397-regulator.c`），实现 vcn18/vcn28/vcn33_bt/vcn33_wifi
     等 LDO，并补 pwrap-mt6735。

7. **固件与用户态**
   - `wmt_loader`（最小实现：设置 chip type SOC / 写 `persist.mtk.wcn.combo.chipid`；
     可选地不探测外部 combo）。
   - `6620_launcher`（SOC flow，默认 mode 3 BTIF；或直接由内核触发 WMT 初始化）。
   - BT HCI 栈（`/dev/stpbt`）、GPS MNL/`/dev/stpgps`、FM 用户态。
   - 固件：`WMT_SOC.cfg`、`WIFI_RAM_CODE_6735`、`mt6627_fm_*`、`MNL.bin`（若 GPS_EMI）。

### 4.4 P2（后续）

8. WLAN 的 cfg80211/nl80211 行为、功耗/休眠、`CONFIG_ARCH_MT6735` 相关的 CPU boost/
   SRAM 选项、BT SCO（btcvsd）/FM 音频、EMI MPU 保护、WDT coredump。

---

## 5. 不确定点 / 待实机验证

1. **WiFi compatible 大小写**：原机 DTB/`temp/mtk-lcm` 是 `"mediatek,wifi"`，但原机
   内核二进制里只有 `"mediatek,WIFI"`（大写，2 处，分别在 `glBusSetIrq` 和
   `apwifi_of_ids` 附近）。如果原机内核确实按大写匹配，那它和原机 DTB 的小写是不匹配的
   （可能原机内核版本与 DTB 来源不同，或 WiFi 走了别的 probe 路径）。搬入的 cm-14.1
   驱动用小写，草案按小写。若换用原机内核那版驱动，需要确认/统一。
2. **GPS compatible**：原机 DTB/内核用 `"mediatek,mt3326-gps"`；搬入的 cm-14.1
   `gps.c` 用 `"mediatek,gps"`。草案两个都写；如果以后只保留一个，注意驱动匹配。
3. **MSDC3 的真实用途**：原机 DTB 配成 SDIO、4-bit、50MHz、non-removable，但原厂
   WLAN gen2 没有 SDIO HIF、WMT 走 BTIF。结论是「不是 WiFi 通路」；但需要原理图或原机
   `dmesg` 确认它到底接了什么（可能是外部 combo 变体/遗留，或某个 SDIO 设备）。
4. **UART1/UART2**：原机 DTB 两个都 okay，init 脚本又提 `/dev/ttyMT2`；但内核只有
   STP-BTIF、launcher 默认 BTIF。结论是「不参与 V168 的 WMT」；仍需原理图/原机日志
   确认 uart1/2 是否另有用途（例如调试/外部模块）。
5. **GPS LNA**：原机 DTB 用 GPIO61（参考板 `fih6737m_65_n1` 用 GPIO79，以 V168 为准）；
   `WMT_SOC.cfg` 里 `wmt_gps_lna_enable=0`，但 `wmt_plat_gps_lna_ctrl()` 仍会无条件
   lookup/select 三个状态。`wmt_gps_lna_pin`/`enable` 在 mt6735 平台代码里没被使用。
   需要确认 GPS 是否真的需要 LNA 控制，以及 `enable=0` 的意图。
6. **toprgu 的 CONN 复位位号**：原厂 `CONSYS_CPU_SW_RST_BIT = BIT(12)`、key
   `0x88<<24`，在 `0x10212018`；主线
   `include/dt-bindings/reset/mediatek,mt6735-wdt.h` 定义
   `MT6735_TOPRGU_CONN_RST = 9`、`MT6735_TOPRGU_RST_NUM = 9`（有效 id 0..8），
   与 bit12 不一致。正式用 `reset_control` 前要核对/修正；bring-up 阶段可直接写
   `0x10212018`（原厂驱动就是这么做的）。
7. **`CONSYS_AP2CONN_OSC_EN` 偏移**：DT 模式头文件是 `+0x700`，硬编码模式是
   `+0x1800`；只用于 force-assert debug pin，不影响正常上电，但说明两套地址可能有历史
   遗留，新驱动要确认。
8. **PMIC LDO 初始状态**：fixed-regulator 不能真正开 LDO；如果 bootloader 没开
   vcn18/vcn33_*，WiFi/BT/GPS 仍无法上电。需要实机确认 bootloader 是否留开，或尽快
   补 pwrap+MT6328。
9. **btif_rx 与 APDMA 共用 IRQ 114**：原机 DTB 两个节点都是 114；原厂 btif 驱动只
   request btif_rx 的 114，不注册 ap_dma。以后若写 APDMA 驱动，需要 IRQF_SHARED 或
   确认硬件是否同一根线。
10. **gps_emi / 预留内存大小**：原机 1MiB、无 gps_emi；`CONFIG_MTK_GPS_EMI=y` 是导入
    defconfig 新增的。`gps_emi.c` 用 `gConEmiPhyBase + 1MiB`，与 1MiB 预留冲突。
    建议先关 `CONFIG_MTK_GPS_EMI`。
11. **vcn28 / co-clock**：`WMT_SOC.cfg` 的 `co_clock_flag=1`，WMT 在 co-clock 模式下
    不使能 vcn28（由 FM 控制）；fixed-regulator 占位不影响这个逻辑，但真正上电时
    FM 的 vcn28 需要 FM 驱动/PMIC。
12. **原机内核 `mediatek,WIFI` 与 DTB 小写不匹配** 可能意味着原机 WiFi 并非通过该
    节点 probe（或原机内核源码与 DTB 不同版本）；如果实机发现搬入驱动 probe 不到
    wifi 节点，优先检查这一点。

---

## 6. 证据索引

**原机 DTB**（`v168-ci/artifacts/boot/dtb/dtb0.dts`）
- `consys-reserve-memory`：181-186
- `conn_peri_base`（`gce@10217000`）：1385
- `btif_tx`/`btif_rx`：1504-1513；`ap_dma`：1500-1503
- `apuart0/1/2`：1540-1590；uart 引脚组：651-700
- `btif`：1724-1729
- `btcvsd`：2044-2048
- `consys`：2050-2065；`wifi`：2067-2072
- `gps`：2277-2278
- PMIC regulators：`ldo_vcn28` 2384-2390、`ldo_vcn33_bt` 2402-2408、`ldo_vcn33_wifi` 2410-2416、`ldo_vcn18` 2564-2570
- `pwrap`：278-281；`toprgu`：1353-1357；`gpslna@0/1/2`：1053-1078
- `msdc3`：72-86

**原厂源码**（`temp/mtk-lcm`；kernel 搬入的 `drivers/misc/mediatek/...` 同内容）
- `connectivity/common/common_main/mt6735/mtk_wcn_consys_hw.c`：
  `apwmt_of_ids` 100-102；`mtk_wmt_probe` 287-330；`mtk_wcn_consys_hw_reg_ctrl` 340-800；
  `mtk_wcn_consys_hw_init` 1117-1160；`reserve_memory_consys_fn`/`RESERVEDMEM_OF_DECLARE` 1110-1115
- `connectivity/common/common_main/mt6735/include/mtk_wcn_consys_hw.h`：
  `CONSYS_*_OFFSET` 75-95；`CONSYS_PWRON_CONFG_EN_VALUE` 131；位定义 135-180
- `connectivity/common/common_main/mt6735/wmt_plat_alps.c`：
  `wmt_plat_eirq_ctrl` 470-550；`wmt_plat_gps_lna_ctrl` 688-735；
  `wmt_plat_soc_co_clock_flag_get` 308
- `connectivity/common/common_detect/wmt_gpio.c`：gpio 名 204-222；`of_find_compatible_node` 244
- `connectivity/common/common_detect/wmt_detect.c`：chip type 230-245；platform driver 279-290
- `connectivity/common/common_main/core/wmt_conf.c`：`wmt_conf_read_file` 432-490；
  `wmt_conf.h`：`CUST_CFG_WMT_PREFIX "/vendor/firmware/"` 35
- `connectivity/wlan/gen2/os/linux/hif/ahb/ahb.c`：`apwifi_of_ids` 184-186；
  `glSetHifInfo` 303-360；`glBusSetIrq` 528-600
- `connectivity/wlan/gen2/os/linux/hif/ahb/include/hif.h`：68/74/175-176；
  `hif_pdma.h`：49/52；`ahb_pdma.c`：175/186/399
- `connectivity/wlan/gen2/Makefile`：84-95（SRAM size）、114（`-D_HIF_SDIO=1`）、248-274（`PLAT_OBJS`）
- `connectivity/wlan/gen2/include/config.h`：44（`MTK_WCN_HIF_SDIO 0`）
- `connectivity/gps/gps.c`：1100-1102；`gps_emi.c`：77-88、128-130、329-330
- `btif/common/mtk_btif.c`：198-199；`btif_plat.c`：196-200、264-292；
  `btif_dma_plat.c`：163-218
- `Documentation/devicetree/bindings/consys/mediatek-consys.txt`、
  `mediatek-consys-memory-reserve.txt`

**原机内核二进制**（`temp/re/stock-Image.bin`，strings）
- `mediatek,mt6735-consys`、`mediatek,btif`、`mediatek,mt3326-gps`、`mediatek,WIFI`（大写）
- `STP-BTIF` 23 处、`wlan_gen2`、`HifAhbProbe`、`HifAhbPltmProbe`、`PDMA>`；
  没有 `STP-UART`/`STP-SDIO`/`stp_uart`/`stp_sdio`/`HIF-SDIO`/`gps_emi`
- `WIFI_RAM_CODE_6735`、`mt6627_fm_*` 等固件字符串

**用户态**（`v168-ci/artifacts/wmt/`、`temp/wmt-userspace-b/`）
- `etc/ramdisk-init/init.project.rc`：`wmtLoader`、`conn_launcher 6620_launcher -p /system/etc/firmware/`、`/dev/ttyMT2` 注释
- `firmware/WMT_SOC.cfg`（`coex_wmt_ant_mode=1`、`wmt_gps_lna_pin=0`、`wmt_gps_lna_enable=0`、`co_clock_flag=1`）
- `bin/6620_launcher` 反汇编：SOC flow 默认 mode 3（BTIF）、combo flow 默认 SDIO、`-m 1/3/4`
- `bin/wmt_loader` strings：外部 combo 检测 / SoC chipid / `persist.mtk.wcn.combo.chipid`

**主线**（`kernel` 分支 `v168-7.3.9`）
- 时钟：`drivers/clk/mediatek/clk-mt6735-pericfg.c`（APDMA/BTIF/MSDC30_3/UART1/2）、
  `clk-mt6735-infracfg.c`（CONNMCU_BUS）；`include/dt-bindings/clock/mediatek,mt6735-*.h`
- 电源域：`drivers/pmdomain/mediatek/mt6735-pm-domains.h`（CONN）、`mtk-pm-domains.h`
  （`SPM_CONN_PWR_CON 0x0280`、`SPM_PWR_STATUS 0x060c`、`SPM_PWR_STATUS_2ND 0x0610`、
  `PWR_STATUS_CONN BIT(1)`）、`include/linux/soc/mediatek/infracfg.h`（`MT6735_TOP_AXI_PROT_EN_CONN`）
- WDT/reset：`drivers/watchdog/mtk_wdt.c`；`include/dt-bindings/reset/mediatek,mt6735-wdt.h`
- PMIC：`drivers/mfd/mt6397-core.c`（mt6328）、`drivers/regulator/mt6397-regulator.c`、
  `drivers/soc/mediatek/mtk-pmic-wrap.c`
- 串口/MMC/pinctrl：`drivers/tty/serial/8250/8250_mtk.c`、`drivers/mmc/host/mtk-sd.c`、
  `drivers/pinctrl/mediatek/`
- 导入提交：`296a25219`、`ce852ae92`；`arch/arm64/configs/v168_defconfig`

---

## 7. 交付物

- `temp/wmt-dts/v168-wmt.dtsi`：主线 DTS 草案（含逐属性依据注释）
- `temp/wmt-dts/v168.dts.patch`：`v168.dts` 末尾加 include 的一行补丁
- `temp/wmt-dts/REPORT.md`：本文件
