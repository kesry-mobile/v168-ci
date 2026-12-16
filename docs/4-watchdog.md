# 4 · 看门狗（WDT）逆向与关闭

- 日期：2026-12-16
- 结论：原机硬件看门狗在 **TOPRGU @ `0x10212000`**；原厂 3.18 内核在 probe 里以 **dual/IRQ 模式接管**（不是关闭）。主线按原厂寄存器语义新增 DT 属性 `mediatek,disable-at-boot`，在 `mtk_wdt` probe 早期把 WDT 停掉，避免 bootloader 留下的看门狗在启动早期复位/打断。
- 实现：kernel `v168-7.3.9` 分支 `c3ba60c`；证据：`artifacts/watchdog/stock-wdt-strings.txt`。

## 1. 逆向对象与方法

1. 从 `artifacts/boot/kernel.zImage` 解出 arm32 `Image`（gzip 偏移 16943 → 14,215,912 字节），对 Image 做字符串与常量扫描：
   - 字符串区：Image 偏移 `12272500..12274800` 是 WDT 驱动（`[name:mtk_wdt&]` 前缀）；
   - 常量：`0x22000000`（MODE KEY）等。
2. 同平台 3.18 源码对照（社区镜像 `CyanogenMod/android_kernel_cyanogen_mt6735`）：
   - `drivers/watchdog/mediatek/wdt/mt6735/mtk_wdt.c`、`mt_wdt.h`
   - `drivers/watchdog/mediatek/wdk/wd_api.c`
   - DTS：`toprgu@10212000 { compatible = "mediatek,mt6735-rgu"; interrupts = <0 0x80 2>; }`，GIC 节点带 `mediatek,wdt_irq = <0xa0>`（0xa0 = SPI 128 的 hwirq）
3. 原机 DTS 印证（`artifacts/boot/dtb/dtb0.dts`）：`toprgu@10212000` 为 `mediatek,mt6735-rgu`，`interrupts = <0x0 0x80 0x2>`，GIC 带 `mediatek,wdt_irq = <0xa0>`。

## 2. 原厂行为（二进制证据）

| 字符串（Image 内） | 结果 | 含义 |
| --- | --- | --- |
| `******** MTK WDT driver probe!! ********` | FOUND（12273351） | 驱动编入并 probe |
| `mtk_wdt_probe : Initialize to dual mode` | **FOUND**（12273626） | probe 走 **dual 模式使能** 分支 |
| `mtk_wdt_probe : Initialize to disable wdt` | **ABSENT** | “disable” 分支未编译 → `CONFIG_MTK_WD_KICKER=y` |
| `MTK WDT register irq` / `mt_wdt` | FOUND | 走 `request_irq`（非 FIQ、非 SPM） |
| `wdt disable spm timer` / `wdt enable spm timer` | ABSENT | `CONFIG_KICK_SPM_WDT` 未开 |
| `MTK_WDT_MODE` / `MTK_WDT_LENGTH` / `MTK_WDT_NONRST_REG` / `mtk_wdt_mode_config` | FOUND | 与原厂驱动源码一致 |

常量：`0x22000000`（MODE KEY）出现 20+ 次；组合常量（如 `0x22000014`）在镜像里搜不到，因为代码是 `readl` 后按位 `ORR`/`BIC` 拼出来的。

**原厂 probe 顺序**（源码 `mtk_wdt_probe`，与字符串吻合）：`request_irq("mt_wdt")` → `mtk_wdt_set_time_out_value(30)`（写 LENGTH）→ `mtk_wdt_restart(WD_TYPE_NORMAL)`（写 RESTART）→ `mtk_wdt_mode_config(TRUE, TRUE, TRUE, FALSE, TRUE)`（EN+IRQ+EXTEN+DUAL+AUTO_RESTART+KEY）→ NONRST bit29 → INTERVAL 低 2 位=2（KERNEL_MAGIC）。

**原厂“关闭”序列**（源码里有，但原厂编译时走不到，正是我们要复用的语义）：

```c
/* 等价于 mtk_wdt_mode_config(FALSE, FALSE, TRUE, FALSE, FALSE) / WK_WDT_DIS */
reg = readl(WDT_MODE);
reg &= ~(MTK_WDT_MODE_ENABLE | MTK_WDT_MODE_EXT_POL | MTK_WDT_MODE_IRQ | MTK_WDT_MODE_DUAL_MODE);
reg |= MTK_WDT_MODE_KEY | MTK_WDT_MODE_EXTEN | MTK_WDT_MODE_AUTO_RESTART;
writel(reg, WDT_MODE);
/* 关闭前先设 30 s 超时并 reload 一次，避免写 MODE 瞬间计数器溢出 */
```

## 3. 寄存器表（`mt_wdt.h`，与主线 `mtk_wdt.c` 定义一致）

| 偏移 | 名称 | 说明 |
| --- | --- | --- |
| 0x00 | WDT_MODE | bit0 EN、bit1 EXT_POL、bit2 EXTEN、bit3 IRQ、bit4 AUTO_RESTART、bit6 DUAL、bit8 CNT_SEL；bit31:24 = KEY `0x22000000` |
| 0x04 | WDT_LENGTH | timeout<<5，bit4:0 = KEY `0x8`；1 s = 64 tick（32 kHz） |
| 0x08 | WDT_RESTART | 写 `0x1971` 喂狗 |
| 0x0c | WDT_STATUS | 复位原因 |
| 0x10 | WDT_INTERVAL | 低 2 位记录启动阶段（preloader=0, uboot=1, kernel=2） |
| 0x14 | WDT_SWRST | 写 `0x1209` 软复位 |
| 0x20 | WDT_NONRST_REG | 原厂 probe 置 bit29 |
| 0x30/0x34 | REQ_MODE / REQ_IRQ_EN | SPM 相关 |
| 0x40 | DRAMC_CTL | |

## 4. 主线实现（kernel `v168-7.3.9`，commit `c3ba60c`）

- `drivers/watchdog/mtk_wdt.c`：新增 `mtk_wdt_disable_at_boot()`，在 `mtk_wdt_probe()` 里 **ioremap 之后、request_irq 之前**，若 DT 节点有 `mediatek,disable-at-boot` 就执行：
  1. 写 LENGTH = `WDT_LENGTH_TIMEOUT(30 << 6) | WDT_LENGTH_KEY`（30 s）；
  2. 写 RESTART = `WDT_RST_RELOAD`（`0x1971`）；
  3. 写 MODE：`(old & ~(EN|EXT_POL|IRQ|DUAL)) | KEY | EXTEN | AUTO_RESTART`（与原厂关闭序列逐位一致）。
- `arch/arm64/boot/dts/mediatek/v168.dts`：`&toprgu { mediatek,disable-at-boot; };`（板级打开，SoC dtsi 不默认开）。
- `Documentation/devicetree/bindings/watchdog/mediatek,mtk-wdt.yaml`：补属性说明，避免 dtbs_check 报未知属性。
- 效果：WDT 停掉后 `mtk_wdt_init()` 读到 `WDT_MODE.EN=0`，不会置 `WDOG_HW_RUNNING`、不会喂狗；之后用户态打开 `/dev/watchdog` 时 watchdog core 走 `.start` 重新使能（正常语义）。
- 为什么不直接在 DTS 里把 `toprgu` 设 `status = "disabled"`：那样驱动根本不 probe，bootloader 留下的 WDT 继续跑、没人喂 → 约 30 s 复位；必须在 probe 里写寄存器停掉。

## 5. 验证

- CI：`kernel.yml` 编译通过（run 见 `docs/0-progress.md` 第 8 条），`v168_defconfig` 中 `CONFIG_MEDIATEK_WATCHDOG=y`。
- 实机预期：串口出现 `mtk-wdt 10212000.reset-controller: watchdog disabled at boot (WDT_MODE=0x2200001x)`；启动过程中不再因 WDT 复位。若要恢复看门狗：删掉 `mediatek,disable-at-boot` 即可（驱动按主线正常逻辑接管）。
- 若 bootloader 的 WDT 超时极短（< probe 时间）仍复位：把这段关闭提前到 `core_initcall`（driver 里已有 `mtk_wdt_get_base_addr` 的早期映射可复用），再验证。

## 6. 复现

```bash
python3 - <<'EOF'
import zlib
k = open("v168-ci/artifacts/boot/kernel.zImage","rb").read()
off = k.find(b"\x1f\x8b\x08")
img = zlib.decompressobj(16+zlib.MAX_WBITS).decompress(k[off:])
open("stock-Image.bin","wb").write(img)          # 14,215,912 B
i = img.find(b"MTK WDT driver probe"); print(hex(i))
print(img[12272500:12274800].decode("latin1"))   # WDT 字符串区
EOF
```
