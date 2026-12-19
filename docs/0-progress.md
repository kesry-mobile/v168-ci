# 0 · 移植进度总览

> `docs/` 的入口文档：记录当前进度，并指向各专题文档。每次有实质进展都更新本文件（编号只增不改名）。

## 当前状态

| 项 | 内容 |
| --- | --- |
| 阶段 | P0 完成 → P1（内核 bring-up）准备 |
| 刚完成 | ① 内核/LK CI 实跑成功（`v168-kernel`、`lk_64.bin`）② ccache 对齐 kesry/edk2-mt6771 并实测命中（增量 45 s）③ 首版 boot.img 带串口 cmdline ④ **看门狗逆向并关闭**（原厂 3.18 内核 probe 用 dual/IRQ 模式接管；主线新增 `mediatek,disable-at-boot` 在 probe 早期按原厂寄存器序列停掉 WDT，CI 已编译通过） |
| 11 | 2026-12-17 | 设备树 reserved-memory 与原机对齐 | **已完成**：用原机静态 DTB（7 节点）+ 实机 `/proc/device-tree`（9 节点）交叉核对，补上 LK 运行时注入的 `reserve-memory-dram_r0/r1_dummy_read`（各 4 KiB，4 KiB 对齐）和 `ram_console`/`pstore`/`minirdump`/`ccci_md1`/`ccci_md3`/`atf_mem` 的 `compatible`，按原机去掉前三个节点的 `no-map`；consys compatible 直接写进 `v168.dts`（去掉 `v168-wmt.dtsi` 的 `&{/path}` 覆盖）；活树 `bootargs` 确认面板 `lcm=1-nt35521_dsi_6735_H`。详见 `docs/2-bootimg-analysis.md` §4.1 |
| 12 | 2026-12-17 | DTS 主线化整理 | **已完成**：`mt6735.dtsi` 的 PSCI 改成 `arm,psci-1.0/0.2`（去掉裸 PSCI 函数号）；把 ATF/ram_console/pstore/minirdump/CCCI/consys/dummy_read 共 9 个保留内存节点从 board dts 收进 SoC dtsi，board 文件只留板级差异；约定能用 dt-bindings 宏的地方不用魔法值（时钟/复位/中断/GPIO/电源域/PHY 已是宏）；细节见 `docs/2-bootimg-analysis.md` §4.2 |
| 13 | 2026-12-17 | Modem（CCCI/ECCCI）移植 | **S0 进行中**：原厂 3.18 `eccci`/`ccci_util`（mt6735 平台）已导入 kernel（commit `551a83bee`），BSP 头文件替身 `ccci_include/`、平台钩子 `ccci_platform_stubs.c`、Kconfig/Makefile 接入、DTS `mdcldma@1000a000`/`ccci_off`、`v168_bringup_defconfig` 打开 CONFIG_MTK_CCCI_DEVICES/ECCCI；首次编译 run `50014756786`；详见 [6-modem-port.md](6-modem-port.md) |
| 14 | 2026-12-17 | 原机 LK 的 K64 路径反汇编确认 | **已完成**：Thumb-2/ARM 反汇编定位 `platform_parse_bootopt`@`0x41E197B0`（第三段 `"64"` → 全局标志置 1，唯一调用者 `0x41E01CDC` 平台初始化）、`boot_linux_fdt`@`0x41E19960`（对齐检查 `0x41E1A24A`、解压上限 `0x1C00000`@`0x41E19F00`、`lk_jump64`@`0x41E1992C` → `smc 0x82000200`@`0x41E1841C`）；证明裁剪到 22.9 MiB 的 Image 原机 LK 可直接引导，**不需要 patch LK**；`fastboot boot` 要支持 arm64 才需 patch `cmd_boot`。modem 移植**暂停**（优先 LK）。见 `docs/1-lk-boot-64bit.md` 末节 |
| 15 | 2026-12-17 | CI 修复：kernel 绿 + LK 工作流绿 | kernel `202e35c51` run `50074324673` **成功**（Image 24,345,088 B / 23.2 MiB、`Image.gz` 9,921,150 B、`v168.dtb` 12,834 B、`boot.img` 12,931,072 B sha256 `f09f22a5…`）；LK 工作流 run `50062405746` **成功**（修 `lk_membase` 为空时 link-base 断言 `int('',16)` ValueError，默认按 `0x41E00000`）。ccci 编译/链接迭代见 `docs/6-modem-port.md` §6（Makefile 平台目录、syscore API、8 参数 `SET_ACCESS_PERMISSON`、pinctrl/clk_buf、重复 `emi_mpu` stub、链接符号、`__weak`→PLT）|
| 16 | 2026-12-17 | LK 路线确认：**不重建、直接 patch 原机 LK** | 用户指出 LK 路线是 patch 原机 LK 而非重建；`lk.yml` 重建工作流已标弃用并去掉 push 自动触发（仅手动 dispatch）。反汇编补充：`cmd_boot`（`0x41E1BAC0`）设 `g_boot_hdr`（`0x41E58198`）但**从不设 64 位标志**（`0x41E581B0`，唯一设置点是平台初始化解析 boot 分区 cmdline）→ `fastboot boot` 引导 arm64 必走 32 位路径；`fastboot flash boot` 无需 patch。见 `docs/1-lk-boot-64bit.md` 末节 |
| 17 | 2026-12-18 | 原机 LK 二进制补丁（`lk-patch` 工作流） | **完成**：新增 `lk/patch_stock_lk.py` + `.github/workflows/lk-patch.yml` + 输入副本 `artifacts/lk/lk-stock.img`；在 `cmd_boot`（`0x41E1BAD6`）插入 `bl` 到 `0x41E3FBCE` 的 38 字节 Thumb 桩，按下载 cmdline 第三段（`cmdline+0x12`）设置 64 位标志 `0x41E581B0`，32 位镜像行为不变；CI run `50208182139` 成功，产物 `lk-patched.img` sha256 `0bbdfe8bb220936943e1e7eaf8da139d2e851bfaf6acf124f4c46a657ee184c6`；校验（sha/原字节/全零桩区/capstone 反汇编/仅两处变化）全部通过。见 `docs/1-lk-boot-64bit.md` 末节 |
| 18 | 2026-12-18 | 两个 LK 产物（社区重建版 + 原机 patch 版） | ① 社区重建（`lk.yml` run `50209801913`，v168-ci `7984fe6`，`dual_mode=true`）：`lk_64.bin` 327,680 B sha256 `8a618d046125afa764f7a66388cf2f13083f74c75545f60a1e95d61295a603fc`；② 原机 patch（`lk-patch` run `50208182139`，v168-ci `ca50e82`）：`lk-patched.img` 524,288 B sha256 `0bbdfe8bb220936943e1e7eaf8da139d2e851bfaf6acf124f4c46a657ee184c6`；两份已放到工作区 `lk_out/`（含对比说明 `lk_out/README.md`）。重建版此前实机反复重启（板级差异），patch 版推荐 |
| 19 | 2026-12-18 | 实机：patch LK 起原机系统 OK；arm64 boot.img 卡 logo ~10s 重启（WDT） | 实机结果：① `lk-patched-stock.img` 能正常引导原机 Android（补丁安全、32 位路径未破坏）；② `fastboot boot` 我们的 boot.img 直接进 Android；③ `fastboot flash boot` 我们的 boot.img → 卡 logo 10~15 s 后重启 = WDT 超时。处理：`mtk_wdt` 的 `disable-at-boot` 提前到 `early_initcall`（kernel `465dd033b`，run `50315283579` 成功，`boot.img` 12,931,072 B sha256 `a7a2ccf3…cb34`，工作区 `kernel_out/boot.img`）；用「是否还重启」判读内核是否跑到 initcall。见 `docs/4-watchdog.md` 末节 |
| 20 | 2026-12-19 | 颜色标记调试 + 打包脚本交叉验证 | ① 内核加 framebuffer 颜色标记（物理 `0x7F000000`）：白=setup_arch/paging_init 之后、红=early_initcall、绿=mtk_wdt probe、蓝=late_initcall、黄=kernel_init 即将运行 `/init`；kernel `c79ff4f95`，run `50336573354` 成功，`boot.img` 12,931,072 B sha256 `920c5038…f5f2`（工作区 `kernel_out/boot.img`）。② 新增 `bootimg-check` 工作流（run `50336932950` 通过）：原机 boot.img 解包件重打包逐字节一致（sha256 `38870e76…8ce3`）+ AOSP `mkbootimg.py` 交叉校验头部/段字节一致 → 排除打包脚本问题。见 `docs/3-64bit-chain.md`、`docs/2-bootimg-analysis.md` |
| 21 | 2026-12-19 | LK 侧颜色标记（marker 模式） | 实机：内核颜色标记没变色（logo → 20 s → 黑屏重启）→ 内核很可能没跑到 `setup_arch`。`lk/patch_stock_lk.py` 新增 `--mode marker`：`0x41E19E74`（进 64 位路径）填**橙 0xE0**、`0x41E1A120`（即将跳转）填**蓝 0x1F**，桩在 `0x41E3FBCE`（56 B），填 fb `0x7F000000` 8 MiB；CI run `50471500331` 成功，`lk-marker.img` sha256 `329386eb…bf8a`（工作区 `lk_out/lk-marker-stock.img`）；flag 与 marker 互斥。见 `docs/1-lk-boot-64bit.md` 末节 |
| 22 | 2026-12-19 | 颜色标记无变化；查内核头 + 发现 platform init ASSERT 死循环 | ① 内核 `Image` 为标准 arm64 头（`ARM\x64` magic、text_offset 0、image_size 25821184、flags 0xa），无额外 Android 头；`boot.img` 为原机 v0 模板（`bootopt=64S3,32N2,64N2`）。② K64 路径解压后在 `tags_addr`(0x4E000000) 查 dtb magic。③ **新发现**：`0x41E01DB6` 调 `0x41E1663C`，非 0 → `0x41E01DBE` `<ASSERT> platform/mt6735/platform.c` → `b .` 死循环（在 boot 命令之前）→ 15~20 s WDT 复位，可解释「完全没颜色」。④ 下一步：用 `lk-marker-stock.img` 引导原机 Android，验证 `0x41E1A120` 是否蓝闪（验证 fb 0x7F000000） |
| 23 | 2026-12-19 | framebuffer 通道失效 → reset（时间信号）探针 | 实机：marker LK 引导原机 Android 也无蓝闪 → 写 `0x7F000000` 屏幕无反应（fb 地址不对或 cmd 模式面板），颜色标记推论作废。新增 `lk/patch_stock_lk.py --mode reset --offset <off>`：插桩写 `WDT_SWRST` 立即复位（再关 WDT + `b .`）→ 走到即立刻重启、没走到仍 ~15 s 复位。产出 `lk-reset-init.img`(0x41E01DB6) / `lk-reset-k64.img`(0x41E19E74) / `lk-reset-jump.img`(0x41E1A120)，CI run `50473696271` 成功，见 `docs/1-lk-boot-64bit.md` 第三轮 |
| 24 | 2026-12-19 | reset 探针实机结果：LK 走到「即将跳转」 | ① jump 探针 + 原机 boot → 20 s 重启不进 Android（信号可用）；② jump/k64 探针 + 我们的 boot → 同样 20 s 重启 → LK 走到 `0x41E1A120` 并执行 `smc 0x82000200`；③ init 探针 → 不亮 logo、USB 提示音、~26 s 重启（该点在显示初始化之前）；④ 核实 `0x41E1A120` 两条路径共用（flag≠0 经 `0x41E1A4D0` 回到 `0x41E1A11A`）。结论：卡点在跳转之后（ATF smc 或内核最早期）。下一步 kernel `988845b8d`（`primary_entry` 第一条指令关 WDT，run `50477368796`） |
| 25 | 2026-12-19 | 内核早期 WDT 探针 | kernel `da73e59cd`（run `50477908765` 成功，boot.img sha256 `9764ad0c…6020`）：`primary_entry` 第一条指令关 WDT（`0x10007000` 写 `0x22000014`，已反汇编确认 `0x413d1068` 起 5 条）。判读：不再 ~20 s 自动重启 = 内核开始执行；仍 ~20 s = 卡在 `smc 0x82000200`（ATF） |
| 26 | 2026-12-19 | 原机 cmdline 分析 + reset 探针改挂住版 | 原机 cmdline：`bootopt=64S3,32N2,32N2`（第三段 32N2 → 原机 32 位；我们 64N2 → 64 位）；`bootreason=wdt_by_pass_pwk`（复位源是 WDT）；`lcm=1-nt35521_dsi_6735_H`（cmd 模式屏 → 写 fb 无效）；`vram=13172736`；`bootprof.lk_t=2432`（LK 仅 2.4 s → SWRST 立即复位版时间信号不可靠）。探针改「关 WDT + b . 挂住」：走到=不再自动重启、没走到=仍 ~20 s；run `50479284736`，`lk_out/lk-reset-{init,k64,jump}.img` = `57dad808…`/`d696be8b…`/`c58fa34f…` |
| 下一步 | ① **当前优先：LK** —— 实机 `fastboot flash boot` 刷最新绿构建的 `boot.img`（run `50074324673`，12,931,072 B，cmdline `64N2`，Image 23.2 MiB < 28 MiB 窗口）；按反汇编确认原机 LK 应能走 K64；失败再看 load_image/ATF ② 回滚镜像 `android/boot.img`；**不要刷** 0x4FF 的 LK 产物 ③ modem S1（`/sys/kernel/ccci/*`、`/dev/ccci_monitor`、`/dev/ttyC0` 探针）等 LK 验证后再做 ④ WMT 运行时验证 |
| 阻塞项 | 实机验证未做；`fastboot flash lk` 未实测（高风险，需回滚预案）；secure boot 对未签名 LK 的校验未知；ATF 是否支持 `0x82000200` 未知 |

## 进度记录

| 编号 | 日期 | 条目 | 状态 | 结论 / 文档 |
| --- | --- | --- | --- | --- |
| 1 | 2026-12-16 | 探查 LK 是否可以引导 64 位内核 | **结论多次更正**：原厂 LK **自带 K64 路径**（`bootopt` 第三段 + ATF），`fastboot boot` **可用**（已引导 Magisk 32 位镜像）；重建 `lk_64.bin` 实机反复重启（板级差异）已放弃；64 位卡点是内核 `Image` 33.7 MiB 超过 LK 的 28 MiB 解压窗口，已用 `v168_bringup_defconfig` 压到 22.9 MiB（见 3 号文档 §3.5） | 引导方案：**原机 LK + 64 位布局 boot.img**（`fastboot flash boot`）；bootshim 仅备选。详见 [3-64bit-chain.md](3-64bit-chain.md) |
| 2 | 2026-12-16 | 拆包 `android/boot.img`：Android 头、dtb 提取与反编译、内核压缩方式、ramdisk | 已完成 | boot image v0 / 页 2048 / 内核 32 位 zImage(gzip) 3.18.19 / 追加 dtb 69560 字节（model `MT6735`）/ ramdisk 含 fstab。产物在 `artifacts/boot/`，详见 [2-bootimg-analysis.md](2-bootimg-analysis.md) |
| 3 | 2026-12-16 | kernel 仓库初始化：`v168-7.3.9` 分支（上游 Linux 7.3.9 源码首次上传） | 已完成 | 分支 `b2f9b55`，96,107 个文件；整树单次推送 pack 约 296 MB，经 gh-proxy 被 `413`，改按 ~250 MB 原始字节拆 7 个提交分批推送，最终树与上游一致（工具：`tools/split-push.py`） |
| 4 | 2026-12-16 | 内核 CI 工作流 + rescue initfs：`.github/workflows/kernel.yml`、`initfs/` | **已完成，首次 Actions 运行成功**（run 49727866659） | ① CI：gh-proxy 克隆 `v168-7.3.9`、ccache（key 含分支 + commit + defconfig 哈希）、`make Image.gz dtbs`、构建 initramfs、`boot.img`（kernel 段 = `Image.gz`+dtb，`kernel_addr 0x40080000`、bootopt `64S3,32N2,64N2`）、artifact `v168-kernel`；② initfs：Alpine 静态 busybox + parted（musl 动态库闭包，sha256 钉死）、configfs CDC-ACM USB 串口、reboot/poweroff 包装，可复现 `initramfs.cpio.gz`（1.8 MB）。首次实跑产物：`Image.gz` 13,651,929 B、`v168.dtb` 9,800 B、`initramfs.cpio.gz` 1,815,751 B、`boot.img` 15,480,832 B（< 16 MiB），artifact `v168-kernel`；已解包复核 boot.img 头（`0x40080000` / `64N2` / dtb 追加）与 initfs 内容。详见 [../initfs/README.md](../initfs/README.md) |

| 5 | 2026-12-16 | kernel `v168-7.3.9` 新增 V168 主线设备树与 defconfig | **已完成，CI 编译通过** | `arch/arm64/boot/dts/mediatek/mt6735.dtsi`（529 行，社区基底 + 本树已有驱动）与 `v168.dts`（177 行，内存/reserved-memory/UART/MMC/USB）、`arch/arm64/configs/v168_defconfig`（2556 个 =y，源自 config-6.18.58）；kernel commit `5ccb99f`。CI 产出 dtb 9,800 B（反编译核对 model=`V168`/`mediatek,mt6735`/4×A53/psci）。详见 [3-64bit-chain.md](3-64bit-chain.md) |
| 6 | 2026-12-16 | LK 64 位出包工作流 `.github/workflows/lk.yml` + 补丁集 | **已完成，第 4 次运行成功**（run 49732477873） | 5 个补丁（bootopt 解析、K64 对齐重定位、V168_FORCE_K64、`-fcommon`、`-fno-stack-protector`）；产出 `lk_64.bin` 327,344 B（sha256 `08534036…d995`），头部 magic `0x58881688`、含 `[LK]jump to K64`/`V168` 标记、不含 `64 bit kernel can't boot`；失败经历：DrvGen 老格式 dws（保留 old_dct 回退）、`-fno-common` 链接冲突、Ubuntu 交叉 gcc 默认 SSP。见 `lk/README.md` | 基于 SoCXin/MT6737 LK（pin commit）打 3 个补丁（bootopt 解析、K64 对齐重定位、V168_FORCE_K64 开关），产出 `lk_64.bin`；见 `lk/README.md` |

| 9 | 2026-12-16 | WMT/WiFi/BT/GPS 三合一驱动移植（原厂全套搬入 + 兼容层 + 用户态逆向 + DTS） | **编译通过 + DTS 合入 + 固件进 initramfs**：kernel `0c202129b`，CI run `49769048087` 成功；`boot.img=16,029,696 B`（16 MiB 余量 747 KB）、`Image.gz=13,664,860 B`、`v168.dtb=11,858 B`、`initramfs=2,348,919 B`（14 个 WMT 固件放 `/vendor/firmware`）；29 个内核提交。待：PMIC 上电验证、内核侧 WMT fallback（bionic 用户态不能跑在 musl initramfs）、实机验证 | ① 搬入 `connectivity/`（WMT/STP/BT/GPS/WLAN gen2/ant/fmradio/gen3，517 文件）、`btif/`（14）、`mt-plat` 头（111）；defconfig 开 `MTK_COMBO`+`CONSYS_6735`+BT/GPS/WIFI，`CFG80211=y`；② 兼容层 `compat/wmt_compat.h`（timeval/do_gettimeofday、class_create、set_fs、dma_zalloc_coherent、隐式 include）+ 按主线改：btif `remove` void、`DRIVER_ATTR_RW`、timer_setup trampoline、Kconfig help、去 `-Werror`、`ARCH_MT6735` 兼容符号；③ 逆向：`artifacts/wmt/REPORT.md`（wmt_loader/6620_launcher ioctl 协议、/dev/wmtWifi、BT/GPS 用户态；结论：SoC 内建 CONSYS、全部 built-in、WLAN 用 gen2）；④ DTS 草案 `artifacts/wmt/dts/`（consys/wifi/btif/gps + consys 预留内存 compatible）；⑤ 缺口：PMIC/pwrap、`conn` 时钟、pinctrl-mt6735、固件路径。详见 [5-wmt-port.md](5-wmt-port.md) |
| 8 | 2026-12-16 | 逆向原机内核的看门狗逻辑并在主线关闭 WDT | **已完成，CI 编译通过**（run 49739643477，kernel `c3ba60c`） | 原机 Image 字符串显示原厂 probe 走 `Initialize to dual mode`（`CONFIG_MTK_WD_KICKER=y`）、无 `Initialize to disable wdt`；按同平台 3.18 源码（`drivers/watchdog/mediatek/wdt/mt6735/mtk_wdt.c`/`mt_wdt.h`）的关闭语义实现：`mtk_wdt.c` 新增 `mtk_wdt_disable_at_boot()`（LENGTH=30 s → RESTART `0x1971` → MODE 清 EN/EXT_POL/IRQ/DUAL + KEY `0x22000000`/EXTEN/AUTO_RESTART），`v168.dts` 给 `&toprgu` 加 `mediatek,disable-at-boot`，binding 补属性。证据：`artifacts/watchdog/stock-wdt-strings.txt`；详见 [4-watchdog.md](4-watchdog.md) |
| 7 | 2026-12-16 | 第一版内核 CI 就绪：ccache 对齐 `kesry/edk2-mt6771` + 串口 cmdline | **已完成，CI 实跑验证** | ① ccache：目录 `$GITHUB_WORKSPACE/.ccache`、`CCACHE_COMPRESS=1`、key = 分支+defconfig 哈希（不含 commit，内容寻址可跨提交复用）、restore-keys 分支前缀回退、失败也保存、全量构建日志 artifact、apt 换官方源+重试；② 实测：run 49733393158 冷 14.5 min → run 49735820657 半命中 5 min → run 49737169229 精确命中 **1 min** → run 49737570085 精确命中 **45 s**；③ boot.img cmdline 默认 `bootopt=64S3,32N2,64N2 console=ttyS0,921600n8 earlycon`（bootopt 在前，与 stock 顺序一致），`v168_defconfig` 加 `CONFIG_CMDLINE` 兜底；④ 产物 `v168-kernel`（Image.gz 13.65 MB / v168.dtb 9.8 KB / initramfs 1.82 MB / boot.img 15.48 MB）。见 `.github/workflows/kernel.yml`、`initfs/README.md` |

> 状态口径：**证据级** = 本机镜像 + 同平台源码 + 同类设备实证齐全，但尚未在本机实机跑通；**已验证** = 本机实测结论。

## 文档索引

| 编号 | 文档 | 内容 |
| --- | --- | --- |
| 0 | 本文件 | 进度与索引 |
| 1 | [1-lk-boot-64bit.md](1-lk-boot-64bit.md) | LK / ATF 引导 64 位内核的机制与证据、实机结论（不能）、bootshim 路线与刷写通路风险 |
| 2 | [2-bootimg-analysis.md](2-bootimg-analysis.md) | 原机 boot.img 结构分析、内核与设备树提取、ramdisk/分区表、对移植的影响 |
| 3 | [3-64bit-chain.md](3-64bit-chain.md) | 64 位启动链路：产物来源、LK 补丁、刷写/回滚、串口验证点、风险与 bootshim 备选 |
| 6 | [6-modem-port.md](6-modem-port.md) | Modem（CCCI/ECCCI）移植：实机 DT 事实、源码来源、已做的适配、阶段计划与风险 |
| 4 | [4-watchdog.md](4-watchdog.md) | 原机看门狗逆向（寄存器/原厂行为/证据）与主线关闭实现 |
| 5 | [5-wmt-port.md](5-wmt-port.md) | WMT/WiFi/BT/GPS 三合一驱动移植：搬入清单、兼容层、用户态逆向、DTS 草案、缺口与下一步 |

预留方向（按需新建，命名 `N-主题.md`）：3 号 内核 7.3.9 初始化记录、4 号 bootshim 方案与内存布局、5 号 设备树适配。

## 维护规则

- 编号连续；文档标题、编号定下后不改名，过期结论在原文标注“已失效”并保留。
- 每条进度写清：时间、结论、证据来源（本机镜像 / 源码 / 社区链接 / 实测）。
- 证据优先级：**本机镜像与实测 > 同平台设备与官方源码 > 论坛经验**；只有论坛说法时，状态记为“待验证”。
