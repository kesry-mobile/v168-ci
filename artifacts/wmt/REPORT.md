# artifacts/wmt — WMT / BT / GPS / WiFi 固件与用户态逆向报告

分析对象：`android/system.img`（V168 原机 `/system`，Android 6 / 32 位 ARM 用户态）、
`v168-ci/artifacts/boot/ramdisk.bin` 解包出的 init rc、原机内核 `Image`
（`temp/re/stock-Image.bin`，由 `boot.img` 的 zImage 解压，3.18.19）、以及参考 MTK 源码
`temp/mtk-lcm/drivers/misc/mediatek/connectivity/`（下称「参考源码」）。
产物清单见 [FILES.md](FILES.md)；复现脚本见 [analysis/README.md](analysis/README.md)。

> 方法说明：本机没有 `objdump`/`llvm-objdump`/`gdb`，ELF 用 `pyelftools` 解析、用 `capstone 5.0.7`
> 反汇编；函数边界来自 `.ARM.exidx`（wmt_loader 39 个、6620_launcher 53 个函数）。
> 关键常量/字符串均对照原始 `strings` 偏移与指令序列核对。参考源码与**原机内核**存在版本差异，
> 凡以参考源码推断的地方都标了「参考源码」；路径/节点等以原机 `Image` 字符串与镜像实文件为准。

---

## 0. 结论速览

1. **这不是「MT6627 外挂 combo」方案，而是 SoC 内建 consys（MT6735/MT6737T 系列）**：
   DTB 有 `consys@18070000 { compatible = "mediatek,mt6735-consys"; }`、`btif@1100c000`、
   `gps { compatible = "mediatek,mt3326-gps"; }`；`/etc/firmware` 里是 `WMT_SOC.cfg` +
   `ROMv2_lm_patch_1_0/1_1_hdr.bin` + `WIFI_RAM_CODE_6735`，没有 `WMT.cfg`。
   `mt6627/` 下的固件是 **FM 专用**（内核 FM 驱动 `FM_ALT` 直接按
   `/etc/firmware/mt6627/mt6627_fm_v{1..5}_{patch,coeff}.bin` 打开，见原机 Image 字符串）。
   6620_launcher 对 chipid `0x6735` 走 `run SOC chip flow`，把 STP/HIF 设为 **BTIF 模式**（mode=3）。
   旁证：launcher 的 combo 支持表只有 `{0x6620,0x6628,0x6630}` 三项（func_20a4 的 3 项表），
   patch 前缀映射也不含 mt6627；若真机是 0x6627 外挂芯片，这套 launcher 根本跑不通。
2. **`wmt_loader` 不写固件、不加载 `.ko`**。它只做：`/dev/wmtdetect` 上检测/设置 combo chipid
   → 设 `persist.mtk.wcn.combo.chipid` → `unlink("/dev/wmtWifi")` → 调 detect 的
   `MODULE_CLEANUP`/`DO_MODULE_INIT` ioctl（原机内核 built-in，均为空操作）→ chown 3 个 proc 节点
   → `setprop service.wcn.driver.ready yes`。二进制里 `load_file`/`init_module` 两个导入**没有任何
   重定位引用**，`filename(%s)`/`load file fail`/`insert <%s> failed` 等字符串是死代码残留。
3. **`6620_launcher` 是内核 WMT 驱动的「用户态代理」**：内核通过 `/dev/stpwmt` 的 `read()/write()`
   给 launcher 发命令串（`open_stp`/`close_stp`/`rst_stp`/`srh_patch`/`baud_<rate>_<fc>`），
   launcher 执行后回 `ok` / `cmd not found` / `resp_<n>`；launcher 用 ioctl 把 patch 元数据交给内核，
   **固件字节由内核自己 `filp_open` 读取并经 STP 下发**，launcher 不写固件内容。
4. **WMT 固件（patch）就是 `ROMv2_lm_patch_1_0_hdr.bin` 和 `ROMv2_lm_patch_1_1_hdr.bin`**
   （各 128,816 / 62,804 B）。launcher 在 `srh_patch` 时扫描 `-p` 目录，按前缀 `ROMv2_lm_patch`
   匹配、解析头部（0x16 处大端 u16 固件版本；0x18 起 4 字节 patchInfo：高半字节=patch 总数 2，
   低半字节=下载序号：`_1_1` 是 1、`_1_0` 是 2），逐个 `SET_PATCH_INFO`，内核按 patchName
   （launcher 填的是**完整路径**）读取文件。
5. **WLAN**：内核 gen2 驱动直接打开 `/etc/firmware/WIFI_RAM_CODE_6735`（原机 Image 字符串
   `/etc/firmware/WIFI_RAM_CODE_` + `WIFI_RAM_CODE`）；`/dev/wmtWifi`（major 153）是 WiFi 电源/模式
   控制节点，`libhardware_legacy.so` 的 `wifi_change_driver_state` 向它写 `"1"`/`"0"`（开/关），
   驱动内部再调 `mtk_wcn_wmt_func_on/off(WMTDRV_TYPE_WIFI)`。**`wpa_supplicant` 不碰 `/dev/wmtWifi`**，
   它用 `-Dnl80211` 操作 WLAN 驱动创建的 `wlan0`，控制口是 `/data/misc/wifi/sockets`。
6. **BT**：`bluetooth.default.so` → `libbt-vendor.so` → `libbluetooth_mtk.so`（或 `_pure`）→
   `open("/dev/stpbt")`；`/dev/stpbt`（major 192）由 `stp_chrdev_bt` 提供，read/write 走 STP 的 BT
   task。**注意：`system.img` 里没有 `/system/bin/bluetoothd`**（init rc 却定义了该服务），见 §8。
7. **GPS**：`mnld` 用 `/dev/stpgps`（major 191，`stp_chrdev_gps`）收发 GPS 数据，候选节点表里还有
   `/dev/ttygserial`、`/dev/gps`；`/dev/gps` 是 `mt3326-gps` 平台驱动（`/sys/class/gpsdrv/gps/*` 电源
   控制，init 里 chown 给 gps）；HAL `gps.mt6737t.so` 不直接开设备节点，通过 socket
   （`/data/gps_mnl/hal2mnld`、`/data/agps_supl/*`）与 `mnld`、`mtk_agpsd` 通信；`wifi2agps` 把 WiFi
   扫描结果送给 AGPS。
8. **模块**：`system.img` 无 `/system/lib/modules/`、无任何 `.ko`；16 个分区镜像里 `vermagic=` 均为 0。
   原机 WMT/STP/GPS/BT/FM/WLAN gen2/**wmt_detect** 全部 built-in（原机 Image 有对应代码/字符串），
   因此**没有模块清单与 vermagic 可提取**。详见 [modules/README.md](modules/README.md)。

---

## 1. 平台判定与设备节点拓扑

### 1.1 DTB / build.prop 证据

`v168-ci/artifacts/boot/dtb/dtb0.dts`：

```
consys@18070000 { compatible = "mediatek,mt6735-consys"; ... }          # 行 2050
btif@1100c000   { compatible = "mediatek,btif"; ... }                   # 行 1724
btif_tx@11000880 / btif_rx@11000900 { compatible = "mediatek,btif_tx/rx"; }
gps             { compatible = "mediatek,mt3326-gps"; }                 # 行 2277
```

`build.prop`：`ro.product.model=V168`、`ro.product.device=Q5C`、`ro.build.fingerprint=alps/full_q5c62q_njx/...:6.0/MRA58K/1505127327`、
`ro.mtk_bt_support=1`、`ro.mtk_gps_support=1`、`ro.mtk_agps_app=1`、`ro.mediatek.version.sdk=4`。

### 1.2 设备节点 / 字符设备（内核侧定义，参考源码）

| 节点 | 主/次设备号 | 内核实现 | 谁打开 | 说明 |
| --- | --- | --- | --- | --- |
| `/dev/wmtdetect` | 154,0（`WMT_DETECT_MAJOR`=154，class `wmtdetect`；节点由 ueventd 创建） | `common/common_detect/wmt_detect.c` | `wmt_loader` | 组合芯片检测/上下电/SDIO autok/模块 init；原机为 built-in |
| `/dev/stpwmt` | 190,0 | `common/common_main/linux/wmt_dev.c`（class `stpwmt`） | `wmt_loader` 不打开；`6620_launcher`、`6620_wmt_concurrency`、`6620_wmt_lpbk`、`stp_dump3` | WMT 控制/命令/固件下载；ioctl + read/write 命令通道 |
| `/dev/wmtWifi` | 153,0 | `wlan/wmt_chrdev_wifi.c`（`WIFI_DEV_MAJOR`=153，class `wmtWifi`） | `libhardware_legacy.so`、`libwifitest.so`；`wmt_loader` 只 `unlink` | 写 `'0'/'1'/'S'/'P'/'A'` 控制 WLAN 电源/STA-P2P/AP 模式 |
| `/dev/stpbt` | 192,0 | `common/common_main/linux/stp_chrdev_bt.c`（`BT_DEV_MAJOR`=192，class `stpbt`） | `libbluetooth_mtk.so` / `libbluetooth_mtk_pure.so` | HCI 数据经 STP BT task；ioctl 取 BT IC 版本/触发 assert |
| `/dev/stpgps` | 191,0 | `gps/stp_chrdev_gps.c`（`GPS_DEV_MAJOR`=191，class `stpgps`） | `mnld` | GPS 数据经 STP GPS task；ioctl 取版本/efuse/co-clock/触发 assert |
| `/dev/gps` | 动态（class `gpsdrv`） | `gps/gps.c`（`mt3326-gps`） | `mnld`（候选表之一） | 旧 MT3326 GPS 平台驱动；同时提供 `/sys/class/gpsdrv/gps/{pwrctl,suspend,state,pwrsave,status}` |
| `/dev/fm` | 193,0 | FM 驱动（`fmradio/`，MT6627 为 `FM_ALT`） | FM 应用/JNI | 原机 `init.mt6735.rc`/`factory_init.project.rc` 里 `mknod`，ueventd 设 media:media |
| `/dev/btif` | 动态（class `btif`，ueventd 0600 system） | `drivers/misc/mediatek/btif/` | 未见用户态二进制引用 | BTIF 硬件通道；内核 STP BTIF 传输在驱动内部用，不经过该节点 |

- 权限：`ramdisk/ueventd.mt6735.rc` 第 21-45 行：`stpwmt`/`wmtdetect`=0660 system:system，
  `stpbt`=0660 bluetooth:net_bt_stack，`stpgps`=0660 gps:gps，`/dev/gps`=0660 gps:system，
  `wmtWifi`=0660 system:system，`fm`=0660 media:media，`btif`=0600 system:system。
- **正常启动用的是 `init.project.rc`**（`init.mt6735.rc` 第 3 行 `import init.project.rc`）：其中
  `/dev/stpwmt`、`/dev/stpgps`、`/dev/stpbt` 的 `mknod` 全被注释，节点由驱动
  `class_create/device_create` 经 ueventd 动态创建；只有 `mknod /dev/wmtWifi c 153 0` 保留
  （`init.project.rc` 第 42 行）。`factory_init.project.rc` 里才有全部 `mknod` 与
  `insmod mtk_wmt_detect.ko`（工厂模式，正常启动不加载）。

### 1.3 启动顺序（ramdisk init rc）

```
on post-fs-data (init.project.rc)
  chmod/chown /dev/ttyMT2 ; mknod /dev/wmtWifi c 153 0 ; ...           # stp* 节点由驱动动态创建
service wmtLoader   /system/bin/wmt_loader            user root group root  class core oneshot
service conn_launcher /system/bin/6620_launcher -p /system/etc/firmware/  user system group system  class core
...
service wpa_supplicant /system/bin/wpa_supplicant -iwlan0 -Dnl80211 -c/data/misc/wifi/wpa_supplicant.conf \
        -e/data/misc/wifi/entropy.bin -dd -I/system/etc/wifi/wpa_supplicant_overlay.conf \
        -O/data/misc/wifi/sockets -g@android:wpa_wlan0          # disabled，由 framework 按需 start
service p2p_supplicant ... -N -ip2p0 ...                        # disabled
service agpsd   /system/bin/mtk_agpsd    user gps  socket agpsd/agpsd2/agpsd3
service wifi2agps /system/bin/wifi2agps  user wifi
service mnld    /system/xbin/mnld        user gps  socket mnld
service bluetoothd /system/bin/bluetoothd -n                    # 二进制在原镜像中不存在（§8）
```

`init.mt6735.rc` 还负责 `start/stop stp_dump`（但 ramdisk 里没找到 `service stp_dump` 定义）、
`chown shell system /proc/driver/wmt_dbg|wmt_aee`、`chown bluetooth radio /dev/ttyGS2`。

---

## 2. 提取产物摘要

- 57 个提取文件（`system.img` 52 + ramdisk init rc 5）+ 7 个 analysis 脚本 = 64 个文件，
  合计 6,649,889 B（6.34 MiB）。明细（含 SHA-256）见 [FILES.md](FILES.md)。
- `firmware/` 14 个：`WMT_SOC.cfg`、`WIFI_RAM_CODE_6735`、`ROMv2_lm_patch_1_0/1_1_hdr.bin`、
  `mt6627/` 10 个 FM 固件；`bin/` 13 个；`lib/` 15 个；`etc/` 15 个（含 5 个 rc）。
- 未拷：`modem_*`/`dsp_*`/`catcher_*`/`fsm_*`/`em_filter_*`/`boot_3_3g_n.rom` 等 modem 固件；
  无 >20MB 文件。`/system/lib/modules/` 不存在（见 modules/README.md）。

### 2.1 `/etc/firmware` 完整清单与取舍

`/etc/firmware` 共 18 个文件 + `mt6627/`（10 个）：

| 文件 | 大小 | 取舍 | 判断 |
| --- | ---: | --- | --- |
| `WMT_SOC.cfg` | 80 | ✅ | 内核 WMT 配置（SOC 流程） |
| `WIFI_RAM_CODE_6735` | 415,408 | ✅ | WLAN gen2 固件（内核 `/etc/firmware/WIFI_RAM_CODE_` + chip） |
| `ROMv2_lm_patch_1_0_hdr.bin` | 128,816 | ✅ | **WMT/consys patch**（见下）；不是 modem |
| `ROMv2_lm_patch_1_1_hdr.bin` | 62,804 | ✅ | 同上 |
| `mt6627/mt6627_fm_v1_patch.bin` / `_v1_coeff.bin` | 1,028 / 1,092 | ✅ | FM（MT6627）patch/coeff |
| `mt6627/mt6627_fm_v2..v5_{patch,coeff}.bin` | 2 / 0（占位） | ✅ | FM 空占位（v2_coeff 2 字节） |
| `boot_3_3g_n.rom` | 13,364 | ❌ | modem（3G boot rom） |
| `modem_1_ltg_n.img` / `modem_1_lwg_n.img` / `modem_3_3g_n.img` | 8.7M / 9.7M / 3.5M | ❌ | modem 镜像 |
| `dsp_1_ltg_n.bin` / `dsp_1_lwg_n.bin` | 1.4M ×2 | ❌ | modem DSP |
| `catcher_filter_*`（3 个） | 5–7K | ❌ | modem catcher filter |
| `em_filter_*`（2 个） | 2K ×2 | ❌ | modem EM filter |
| `fsm_cust/rf/rw_df_3_3g_n.img`（3 个） | 5–23K | ❌ | modem FSM 表 |

**BT/GPS 没有独立固件文件**：`/etc/firmware` 里除 FM 与 WiFi 外只有 WMT patch。两个
`ROMv2_lm_patch_*` 是 consys 的 system patch（`patch/sys_patch_bin_{t,ilm,tcm}.c`），
内容含 GPS/BT/WiFi 共存代码：`1_0` 有 `Patch_GPS_Reroute_DMA_RX/TX_APB_DONE`、`GPS rb: r=%d, w=%d`；
`1_1` 有 `[GPS DESENSE] send GPS ON/OFF event to wifi`、`Titus - VAR_WIFI_READY/EXIT`、
`Titus - wmt_on_off_event LTE`、`exp_main: jump from cos_assert`。即 **WMT/BT/GPS/FM/WiFi 共存
所需的 connectivity patch 都在这两个文件里**，由 WMT 驱动经 STP 下发（§4.3/§4.4）；WiFi 另有
`WIFI_RAM_CODE_6735`（RAM code），FM 另有 `mt6627/*`。

---

## 3. `wmt_loader` 逆向

**ELF**：`bin/wmt_loader`，17,968 B；ELF32 ARM EABI5 PIE（ET_DYN），Thumb-2（`_start` 0xfc0 为 ARM），
GCC 4.9.x-google / clang 3.6；NEEDED：`libcutils.so`、`libc++.so`、`libdl.so`、`libc.so`、`libm.so`。
`_start` 0xfc0，**main 0x9a4**，模块初始化函数 **func_0x10f8**；其余大量函数是 libc++abi/libunwind
（`_Unwind_*`、寄存器名表等）。日志 tag `wmt_loader`。

### 3.1 启动流程（main 0x9a4 反汇编归纳）

```
1) fd = open("/dev/wmtdetect", O_RDWR=0x102)
   失败：log "Can't open device node(%s) count(%d)"，usleep(300ms=0x493e0)，重试（死循环）
2) property_get("persist.mtk.wcn.combo.chipid") → strtoul(...,16)
   chipid 在 19 项有效表内？（.rodata 0x3600）
     {0x6620,0x6628,0x6630,0x6572,0x6582,0x6592,0x8127,0x6571,0x6752,0x6735,
      0x321,0x335,0x337,0x8163,0x6580,0x6755,0x326,0x6797,0x279}
   ├─ 有效且 == 0x6630：重试最多 10 次：
   │     ioctl(PWR_ON 0x80047706) → ioctl(EXT_CHIP_DETECT 0x80047702)
   │     → ioctl(GET_CHIP_ID 0x80047700) → ioctl(DO_SDIO_AUDOK 0x80047708, chipid)
   │     → ioctl(PWR_OFF 0x80047707)；失败则 usleep(500ms) 重试
   └─ 有效且 != 0x6630：直接跳到 SET_CHIP_ID（跳过检测）
   └─ 无效/缺失：
        ioctl(PWR_ON 0x80047706)
        ioctl(EXT_CHIP_DETECT 0x80047702)
          ├─ 检测到：ioctl(GET_CHIP_ID 0x80047700) → chipid；log "external combo chip detected"
          │          log "chipid (0x%x) detected"；property_set("persist...","0x%04x")
          │          ioctl(DO_SDIO_AUDOK 0x80047708, chipid)
          └─ 未检测到：log "no external combo chip detected, get current soc chipid"
                     ioctl(GET_SOC_CHIP_ID 0x80047703) → chipid；log "soc chipid (0x%x) detected"
                     property_set("persist...","0x%04x")
        ioctl(PWR_OFF 0x80047707)；失败/无效 chipid 时重试（500ms）
   （property 里写的是检测到的**原始** chipid，如 MT6735 的 "0x0321"；后续才归一化成 0x6735）
3) ioctl(SET_CHIP_ID 0x40047701, chipid)
4) unlink("/dev/wmtWifi")  → log "remove wmtWifi returns:%d, errno:%d"
5) 归一化 chipid：0x321 或 (chipid&~2)==0x335 → 0x6735；0x326 → 0x6755；0x279 → 0x6797
6) func_10f8(fd, chipid)：ioctl(MODULE_CLEANUP 0x80047705) → ioctl(DO_MODULE_INIT 0x80047704)
   失败分别 log "do WMT-DETECT module cleanup failed: %d" / "do kernel module init failed: %d"；
   成功 log "do kernel module init succeed: %d"（返回值 0）
7) close(fd); gLoaderFd = -1
8) chown("/proc/driver/wmt_dbg", 2000, 1000)   # system:system
   chown("/proc/driver/wmt_aee", 2000, 1000)
   chown("/proc/wmt_tm/wmt_tm", 0, 1000)        # root:system
9) property_get("service.wcn.driver.ready")；strcpy(buf,"yes")；property_set(...,"yes")
```

### 3.2 ioctl 表（`/dev/wmtdetect`，`WMT_DETECT_IOC_MAGIC='w'=0x77`，参考源码 `wmt_detect.h`）

| 值 | 宏 | 内核动作（`wmt_detect.c`） |
| --- | --- | --- |
| `0x80047700` | `COMBO_IOCTL_GET_CHIP_ID` (`_IOR('w',0,int)`) | `mtk_wcn_wmt_chipid_query()`，返回 chipid（SOC 桩返回 `gConnectivityChipId`） |
| `0x40047701` | `COMBO_IOCTL_SET_CHIP_ID` (`_IOW('w',1,int)`) | `mtk_wcn_wmt_set_chipid(arg)`（SOC 为 `mtk_wcn_stub_alps.c:431` 的桩：存 `gConnectivityChipId`） |
| `0x80047702` | `COMBO_IOCTL_EXT_CHIP_DETECT` | `wmt_detect_ext_chip_detect()`（读 BGF_EINT 引脚 + SDIO 检测） |
| `0x80047703` | `COMBO_IOCTL_GET_SOC_CHIP_ID` | `wmt_plat_get_soc_chipid()` → `PLATFORM_SOC_CHIP`（MT6735=0x0321） |
| `0x80047704` | `COMBO_IOCTL_DO_MODULE_INIT` | `do_connectivity_driver_init(arg)`（仅 `MTK_WCN_REMOVE_KO` 时；否则空操作） |
| `0x80047705` | `COMBO_IOCTL_MODULE_CLEANUP` | `sdio_detect_exit()`（同上，否则空操作） |
| `0x80047706` | `COMBO_IOCTL_EXT_CHIP_PWR_ON` | `wmt_detect_chip_pwr_ctrl(1)` + `wmt_detect_sdio_pwr_ctrl(1)` |
| `0x80047707` | `COMBO_IOCTL_EXT_CHIP_PWR_OFF` | 关电 |
| `0x80047708` | `COMBO_IOCTL_DO_SDIO_AUDOK` | `sdio_detect_do_autok(arg)` |

- 这些值全部与 `wmt_detect.h` 第 82-90 行宏一一对应；`wmt_loader` 里出现的立即数
  `0x80047700/02/03/06/07/08`、`0x40047701`、`0x80047704/05` 与之一致。
- 原机内核里 detect 驱动 built-in（`WMT-DETECT` 字符串 49 次、`wmt_detect_driver_init` 等符号），
  所以 `MODULE_CLEANUP`/`DO_MODULE_INIT` 在 `MTK_WCN_REMOVE_KO` 未定义时只打印
  `no MTK_WCN_REMOVE_KO defined` 并返回 0 → wmt_loader 记录 `do kernel module init succeed: 0`。

### 3.3 「不写固件 / 不 insmod」的证据

- 动态符号表里 `load_file`、`init_module` 是 **UND 且无任何 `.rel.plt`/`.rel.dyn` 引用**：
  `.rel.plt` 27 项（`__libc_init/__cxa_atexit/.../ioctl/open/property_get/...`）不含它们；
  `.rel.dyn` 仅 `__stack_chk_guard`、`stderr` 两个具名项。即这两个导入在本构建中**从未被调用**。
- 字符串 `filename(%s)`(0x2a7c)、`load file fail`(0x2a8a)、`insmod module fail(%d)`(0x2a9a)、
  `insert <%s> failed, len(%d), iret(%d), retrying`(0x2ab2)、`insert <%s> succeed,len(%d)`(0x2ae3)
  在 `.text` 中**找不到任何指向它们的 prel31 字面量**（扫描 `temp` 脚本见 analysis/README），
  是链接时被 GC 掉函数留下的 `.rodata` 残串。
- `func_10f8`（唯一的「模块」相关函数）只做两个 ioctl（0x80047705 / 0x80047704），没有文件操作。
- 因此 **wmt_loader 的「固件写入设备」= 无**；固件由内核 WMT 驱动在 launcher 的 patch 信息指导下
  通过 STP 下发（§4.4/§5）。

### 3.4 其它

- `/dev/wmtWifi` 的 `unlink` 在 `SET_CHIP_ID` 之后、`MODULE_INIT` 之前；推测是去掉 init 里
  `mknod` 的静态节点，让 `wmt_chrdev_wifi` 的 `device_create(class "wmtWifi")` 经 ueventd
  重新创建（`ueventd.mt6735.rc` 有 `wmtWifi 0660 system system`）。**属推断**。
- `0x6630` 特殊分支与 `DO_SDIO_AUDOK` 是给外挂 MT6630（SDIO）用的；本机 SOC 流程
  （无外挂芯片 → `GET_SOC_CHIP_ID`）不会走到 SDIO autok。

---

## 4. `6620_launcher` 逆向

**ELF**：`bin/6620_launcher`，31,256 B；ELF32 ARM PIE/Thumb-2，GCC 4.9.x-google / clang 3.6；
NEEDED：`libcutils.so`、`libc++.so`、`libdl.so`、`libc.so`、`libm.so`。
**main 0x1144**；日志 tag `6620_launcher`；版本串 `MTK WCN combo tool set, version 1.0-release`。
`init` 以 `-p /system/etc/firmware/` 启动（`init.project.rc` 第 167 行）。

### 4.1 启动流程（main 0x1144 + 辅助函数）

```
A. 等 property service.wcn.driver.ready == "yes"（每 300ms 轮询）      # 0x1196-0x11e6
B. fd = open("/dev/stpwmt", O_RDWR) 重试（每 300ms）                    # 0x11e8-0x120c
C. func_231c 取 chipid：
     property_get("persist.mtk.wcn.combo.chipid") → strtoul
     若属性为空/不支持（func_20a4 只认 0x6620/0x6628/0x6630 三个 combo 芯片）：
        ioctl(fd, WMT_IOCTL_WMT_QUERY_CHIPID 0x8004a016, 0) → 返回值即 chipid
        成功则 sprintf "0x%04x" 写回 property；失败则 usleep 后重试
     # 本机 SOC：property 为 "0x0321"（0x321 不在 3 项 combo 表里）→ 走 QUERY_CHIPID；
     # 参考源码 SOC 的 chipid 存于 common_detect/mtk_wcn_stub_alps.c 的 gConnectivityChipId，
     # 由 wmt_loader 的 SET_CHIP_ID 写入、QUERY_CHIPID 读回（值即 wmt_loader 设的原始 chipid）
D. chipid 归一化：0x321 或 (x&~2)==0x335 → 0x6735（"for denali chipid convert"）；
   0x326 → 0x6755（"for jade chipid convert"）
   （注：0x279→0x6797 是 wmt_loader 做的；launcher 这里不处理 0x279）
E. 分支：
   SOC 列表 = {0x6735,0x6752,0x6592,0x6571/0x6572,0x8127,0x8163,0x6580/0x6582,0x6755,0x6797}
   ├─ SOC flow（本机 0x6735 走这里）：log "run SOC chip flow"
   │    stp_mode = 3（BTIF）；memset(patch 目录缓冲 0x83f8)
   │    getopt 只解析 -m/-p（-m 改 stp_mode、-p 设 patch 目录；其余选项 → func_318c 打印 usage 后 exit）
   │    ioctl(SET_PATCH_NAME 0x4004a004, buf=0x8a10[空串])
   │    ioctl(SET_STP_MODE  0x4004a005, 0x23)   # (3&0xf)|0x20：BTIF + FM_COMM，无 baud
   │    func_249c()  coredump 配置
   │    → 直接跳到公共段（0x1b86），不读 WMT.cfg、不调 TELL_CHIPID
   └─ combo flow：log "run combo chip flow"
        读 /system/etc/firmware/WMT.cfg（本镜像不存在，仅 combo 路径需要）
        解析 "mt6620.defAnt"/"mt6628.defAnt"/"mt6630.defAnt" → ant 配置文件名
        默认 mode 表：0x6620/0x6628/0x6630 → 1（UART）
        构建 patch 前缀：mt<chip> 映射为 ROMv1/ROMv2/ROMv2_lm/ROMv3 + "_patch"
          （mt6755/6752/6735/8163/6580 → "ROMv2_lm_patch"）
        校验（func_3234）：无 patch 目录且无 patch 文件 → "MCU patch name or patch not found, exit."
          mode 非法 → 默认 4（SDIO）；UART 模式默认 tty=/dev/ttyMT2、baud=4000000
        getopt：-m mode -d uart -b baud -c flow -p patchdir -n patchfile
        位置参数：baud / patchfile / flowcontrol
        ioctl(SET_PATCH_NAME 0x4004a004, patch 文件路径)
        ioctl(PORT_NAME 0xc004a014, tty 名)   # 仅 UART 模式
        ioctl(SET_STP_MODE 0x4004a005, mode|0x20|(baud<<8))
        ioctl(WMT_CFG_NAME 0xc004a015, "<patchdir>/<WMT.cfg 的 defAnt 值>")
          # 默认值 mt6620_ant_m3.cfg 等；本机 SOC 流程不调用
F. 公共段（0x1b86 起）：
   ioctl(SET_LAUNCHER_KILL 0x4004a00d, 0)
   ioctl(0x8004a01c, 0)  → 若返回 0：log "no supported always power on"
                            若非 0：pthread_create(pwr_on_conn 线程 0x2280)
   pwr_on_conn 线程：pthread_setname "pwr_on_conn"；log "enter power on connsys flow"；
       最多 20 次 ioctl(LPBK_POWER_CTRL 0x4004a007, 1)，失败则 ioctl(...,0) + usleep(1s) 重试；
       成功/放弃后 pthread_detach
   安装信号处理：SIGCHLD(17)/SIGPIPE(13) 忽略；SIGTERM(15) → 打印 "sig_term..."、
       ioctl(SET_LAUNCHER_KILL 0x4004a00d, 1) 后退出；SIGINT(2) → 打印 "sig_hup..." 后退出
   poll(fd, POLLIN, 2000ms) 循环：
       read(fd, buf, 0xff) → 按表 0x8388 分发 → 写回 "ok"/"cmd not found"/"resp_%d"
```

### 4.2 ioctl 表（`/dev/stpwmt`，`WMT_IOC_MAGIC=0xa0`，参考源码 `wmt_dev.c` 第 79-98 行）

| 值 | 宏 | 触发点 | 内核动作 |
| --- | --- | --- | --- |
| `0x4004a004` | `WMT_IOCTL_SET_PATCH_NAME` (`_IOW(0xa0,4,char*)`) | SOC 流程（空串）/combo 流程 | `wmt_lib_set_patch_name(buf)`（最多 NAME_MAX=255） |
| `0x4004a005` | `WMT_IOCTL_SET_STP_MODE` (`_IOW(0xa0,5,int)`) | 两条流程 | `wmt_lib_set_hif(arg)`：低 4 位=1 UART/3 BTIF/4 SDIO；bit2-3=UART 流控；bit4-7=FM 模式（2=COMM）；bit8+=baud |
| `0x4004a007` | `WMT_IOCTL_LPBK_POWER_CTRL` | pwr_on_conn 线程 | `arg&1` → `mtk_wcn_wmt_func_on/off(WMTDRV_TYPE_LPBK)`（即给 connsys 上电） |
| `0x4004a00c` | `WMT_IOCTL_GET_CHIP_INFO` (`_IOR(0xa0,12,int)`) | `srh_patch`（arg=2） | arg 0=CHIPID / 1=HWVER / 2=FWVER；返回 `wmt_lib_get_icinfo()` |
| `0x4004a00d` | `WMT_IOCTL_SET_LAUNCHER_KILL` | 公共段(0)、SIGTERM(1) | `wmt_lib_set_stp_wmt_last_close(1/0)` |
| `0x4004a00e` | `WMT_IOCTL_SET_PATCH_NUM` | `srh_patch` 首个 patch | `wmt_lib_set_patch_num(n)`，n∈1..MAX_PATCH_NUM |
| `0x4004a00f` | `WMT_IOCTL_SET_PATCH_INFO` | 每个 patch 文件 | `copy_from_user(WMT_PATCH_INFO)`，按 `dowloadSeq-1` 入数组，收齐后 `wmt_lib_set_patch_info()` |
| `0xc004a014` | `WMT_IOCTL_PORT_NAME` (`_IOWR(0xa0,20,char*)`) | combo UART 模式 | 记录 tty 名；**参考源码 switch 未实现该 case（落 default 返回 0）**，原机内核应有处理（待确认） |
| `0xc004a015` | `WMT_IOCTL_WMT_CFG_NAME` (`_IOWR(0xa0,21,char*)`) | combo 流程 | `wmt_conf_set_cfg_file(buf)` |
| `0x4004a017` | `WMT_IOCTL_WMT_TELL_CHIPID` | combo 流程 | `mtk_wcn_hif_sdio_tell_chipid(arg)` + 合并 if 标志（仅 6628/6630/6632） |
| `0x4004a018` | `WMT_IOCTL_WMT_COREDUMP_CTRL` | func_249c | `mtk_wcn_stp_coredump_flag_ctrl(arg)` |
| `0x8004a016` | `WMT_IOCTL_WMT_QUERY_CHIPID` (`_IOR(0xa0,22,int)`) | 取 chipid 回退 | `mtk_wcn_wmt_chipid_query()` |
| `0x8004a01c` | **nr=28，参考源码中无此定义** | 公共段 | 原机内核特有；语义未确认（见 §9） |

> `0x4004a00e/0f` 的 `_IOW` 参数是 int/char*（32 位），所以 size 字段=4；
> `0x8004a01c` = `_IOR(0xa0,28,int)`。参考源码 `wmt_dev.c` 的 switch 只到 27/29/30，
> 因此 nr=28 是**原机内核与参考源码的差异点**。

### 4.3 `srh_patch`：固件 patch 的发现与元数据（func_0x2740，0x2740）

```
1) ioctl(fd, WMT_IOCTL_GET_CHIP_INFO 0x8004a00c, 2) → fwVersion；log "fwVersion:0x%04x"
2) 构造 patch 前缀（由 chipid 决定）：
     "mt%04x" → 归一化映射：
       0x6620/0x6628/0x6630            → 5 字节拷贝（ROMv1/ROMv2 之一）
       0x8127/0x6571                   → 5 字节拷贝（ROMv1/ROMv2/ROMv3 之一）
       0x6755/0x6752/0x6735/0x8163/0x6580 → 8 字节拷贝 = "ROMv2_lm"（已确认）
       0x6797                          → 5 字节拷贝（ROMv1/ROMv2/ROMv3 之一）
     再 strcat "_patch"；log "patch name pre-fix:%s"
     → 本机 mt6735 得到前缀 "ROMv2_lm_patch"
3) 目录 = struct[4]（-p 参数，init 传 /system/etc/firmware/），缺省 "/etc/firmware"；
   opendir 失败 → log "patch path cannot be opened"，返回 -1
4) 对每个 dirent：d_name 以该前缀开头才处理
     path = 目录 + "/" + d_name；log "%s\n"（打印路径）
     open(path, O_RDONLY)；失败 → log "open patch file(%s) failed"
     lseek(fd, 0x16, SEEK_SET)；失败 → "seek failed"
     读 2 字节（0x16→sp+0x31，0x17→sp+0x30）组成 u16 = 大端值；log "fw Ver in patch: 0x%04x"
       与 fwVersion 低字节比较，不等则跳过该文件（close 后下一个）
     读 4 字节（偏移 0x18）→ patchInfo；log "read patch info:0x%02x,0x%02x,0x%02x,0x%02x"
     byte0 高半字节 = patch 总数 gpatchnum；低半字节 = 下载序号 gdwonseq
     首个文件：log "gpatchnum = [%d]"；ioctl(SET_PATCH_NUM 0x4004a00e, gpatchnum)
     每个文件：log "gdwonseq = [%d]"；
       填 WMT_PATCH_INFO { dowloadSeq=gdwonseq; addRess[0..3]; patchName[0..255]=完整路径 }
       ioctl(SET_PATCH_INFO 0x4004a00f, &info)
     close(fd)，继续下一个 dirent
5) closedir；返回 0
```

`WMT_PATCH_INFO`（参考源码 `core/include/wmt_lib.h:149-154`，大小 0x108）：

```c
typedef struct { UINT32 dowloadSeq; UINT8 addRess[4]; UINT8 patchName[256]; } WMT_PATCH_INFO;
```

本机两个 patch 文件的实际头部（`firmware/ROMv2_lm_patch_*.bin`，偏移 0x10 起）：

| 文件 | 0x10..0x15 | 0x16..0x17（大端） | 0x18..0x1b patchInfo | 高半字节→总数 | 低半字节→序号 |
| --- | --- | --- | --- | --- | --- |
| `ROMv2_lm_patch_1_0_hdr.bin` | `"1636"` + `8a 00` | `8a 00` = 0x8a00 | `22 00 06 00` | 2 | **2** |
| `ROMv2_lm_patch_1_1_hdr.bin` | `"1636"` + `8a 00` | `8a 00` = 0x8a00 | `21 00 0e f0` | 2 | **1** |

即 `_1_1` 先下（seq 1）、`_1_0` 后下（seq 2），`SET_PATCH_NUM=2`。文件开头 0x00..0x0f 是 ASCII
`"20170220100539a\n"`（时间戳），0x10..0x13 是 `"1636"`，0x14..0x15 是 `8a 00`。

> 说明：launcher 在把 4 字节 patchInfo 写入 `WMT_PATCH_INFO.addRess` 后，还会执行
> `strb r8,[r4,#4]`（r8=0），即把 `addRess[0]` 清零；因此内核日志里 `address info` 的第 0 字节是 0，
> 后 3 字节来自文件 0x19..0x1b。参考源码 `wmt_dev.c` 只把 `addRess` 打进 debug 日志，不参与寻址；
> 该字段的语义/是否与参考源码结构一致**未完全确认**（§9）。

### 4.4 内核如何取到固件字节（参考源码 + 原机 Image 字符串）

- `wmt_ctrl_get_patch()`（`core/wmt_ctrl.c:807-835`）：先按 `pFullPatchName`（即
  `WMT_PATCH_INFO.patchName`，launcher 填的完整路径）`wmt_dev_patch_get()` → `filp_open()` 读入
  `vmalloc` 缓冲；失败再用 `pDefPatchName`（`gDevWmt.cPatchName`，即 `SET_PATCH_NAME` 的值）。
- `wmt_ic_soc.c`/`wmt_ic_6620.c` 等把 patch 分片后经 STP 发给芯片（`wmt_ctrl_patch_dl` 系列）。
- 结论：**固件不是用户态写进 `/dev/stpwmt` 的**；`/dev/stpwmt` 只传命令与元数据，patch 文件由
  内核 `filp_open("/system/etc/firmware/ROMv2_lm_patch_*.bin")` 读取后经 STP（BTIF）下发到 connsys。

### 4.5 `/dev/stpwmt` 的 read/write 命令协议（内核 ↔ launcher）

内核侧（参考源码）：

- `wmt_ctrl_ul_cmd()`（`wmt_ctrl.c` 约 410-445 行）：把命令串放进 `gDevWmt.cCmd` 并置
  `WMT_STAT_CMD`，等待 `wmt_lib_trigger_cmd_signal()`；`WMT_read()` 把 `wmt_lib_get_cmd()` 的字符串
  `copy_to_user` 给 launcher（`wmt_dev.c:780-800`）。
- `WMT_write()`（`wmt_dev.c:764-778`）：读 launcher 写回的字符串，`strncasecmp(buf,"ok",NAME_MAX)==0`
  → 成功（signal 0），否则失败（signal -1）。
- 命令串来源：`wmt_ctrl_stp_open()` → `"open_stp"`（仅 UART）；`wmt_ctrl_stp_close()` → `"close_stp"`
  （仅 UART）；`wmt_ctrl_patch_search()` → `"srh_patch"`；`wmt_ctrl_host_baudrate_set()` →
  `"baud_%d_%d"`（仅 UART）。`"rst_stp"` 参考源码里未见调用点，但 launcher 支持。

launcher 侧（0x8388 表，11 项：`{命令串指针, 处理函数}`）：

| 命令 | 处理函数 | 行为 |
| --- | --- | --- |
| `baud_115200_0` … `baud_4000000_0`（7 项） | 0x3068 起的 7 个薄封装 | `setup_uart_param(g_stp_fd, baud, &stpUartConfig.flowctrl)`：termios 改波特率/流控（0x2d58） |
| `open_stp` | 0x2188 | 仅 stp_mode==1（UART）：`open(g_tty_node, O_RDWR)` → `ioctl(TIOCSETD 0x5423, &ldisc=0x10 N_MTKSTP)` → `ioctl(0x400455c8 HCIUARTSETPROTO, 0)`；失败打印 "Can't set ldisc to N_MTKSTP"/"Can't set HCIUARTSETPROTO" |
| `close_stp` | 0x269c | `ioctl(TIOCSETD, 0)` 恢复 N_TTY → `close` |
| `rst_stp` | 0x272c | `close_stp` + `open_stp` |
| `srh_patch` | 0x2740 | §4.3 |

launcher 主循环（0x1be8-0x1da6）：`poll(fd, 2000ms)` → `read(fd, buf, 0xff)` → 查表；命中则调处理函数，
返回 0 → 回 `"ok"`；返回 1 → 回 `"cmd not found"`；其他 → `"resp_%d"`；`write(fd, resp, len)`；
失败时 `fprintf(stderr, "write resp(%d) fail: len(%d), errno(%d, %s)")`；日志 `cmd(%s) resp(%s)`。
**注意：`open_stp`/`close_stp`/`rst_stp`/`baud_*` 只对 UART 模式有意义；本机 SOC/BTIF 模式下内核
直接调 `mtk_wcn_stp_open_btif()`，不会发这些命令，实际只有 `srh_patch` 会被触发。**

### 4.6 其它细节

- `func_249c`（coredump 配置）：读 `ro.build.type`（"eng"/"userdebug"）与
  `service.wcn.coredump.mode`，决定 aee/stp_dump/disabled，再
  `ioctl(fd, WMT_IOCTL_WMT_COREDUMP_CTRL 0x4004a018, mode)`；日志
  `Connectivity coredump set default aee mode: %d` / `set aee mode` / `set stp_dump mode` /
  `is disabled!` / `get coredump_mode property(%s) failed` / `get system build type(%s) failed`。
- `func_2d58`（`setup_uart_param`）：`tcgetattr` → `cfmakeraw` → `cfsetispeed/cfsetospeed` →
  `c_cflag` 里 `CLOCAL`、`CRTSCTS`（hw flow）；`c_iflag` 里 `IXON/IXOFF/IXANY`（sw flow）→
  `tcsetattr` → `tcflush`；日志 `ti.c_cflag=...`、`(ori)/(aft)ti.c_iflag/c_cflag`、
  `stpUartConfig->fc= %d (0:none,sw,hw,linux)`、`%s: BAUD: error to get/set serial_struct` 等。
  默认 tty `/dev/ttyMT2`、默认 baud 4,000,000（0x3d0900）、流控默认 0。
- `func_231c` 的 chipid 回退：`WMT_IOCTL_WMT_QUERY_CHIPID` 返回 >0 才接受，并写回
  `persist.mtk.wcn.combo.chipid`（`"0x%04x"`），随后 `property_get` 复核。
- `WMT.cfg`：仅 combo 流程读 `/system/etc/firmware/WMT.cfg`（fopen 失败只打
  `%s cannot be opened, errno:%d` 并继续用默认值）。本镜像没有该文件；本机 SOC 流程不读它。
- 字符串引用情况：`cmd not found`/`resp_%d`/`cmd(%s) resp(%s)`/`write resp(%d) fail...` 都在主循环里
  被引用（0x1cfa-0x1da2），usage 文本由 func_318c 打印；**未发现 app 逻辑的死串**
  （与 wmt_loader 不同）。

### 4.7 其它 `/dev/stpwmt` 客户端（按二进制里的 ioctl 立即数）

| 工具 | 大小 | 用到的 ioctl | 说明 |
| --- | ---: | --- | --- |
| `6620_wmt_lpbk` | 17,920 B | `0x4004a007` LPBK_POWER_CTRL、`0xc004a008` LPBK_TEST、`0xc004a01a` ADIE_LPBK_TEST | WMT 回环/ADI 回环产测：`6620_wmt_lpbk type count length delay` |
| `6620_wmt_concurrency` | 18,008 B | `0x4004a006` FUNC_ONOFF_CTRL | 并发压测：`wmt_concurrency looptimes bitmask on2offtime off2ontime`，反复 func on/off |
| `stp_dump3` | 30,252 B | 未见 WMT ioctl 立即数 | 打开 `/dev/stpwmt` 读 STP 调试数据，写 `/data/misc/stp_dump/`；有 `coredump patch`、`STP_DBG` 等串 |

三者都只 open `/dev/stpwmt`（无 `/dev/wmtdetect`），不碰固件文件。

---

## 5. `/dev/wmtWifi`、WLAN 固件与 `wpa_supplicant`

### 5.1 `/dev/wmtWifi`（`wmt_chrdev_wifi.c`，major 153）

- 驱动注册 class `"wmtWifi"`、device `"wmtWifi"`；`WIFI_write()` 接受单字符命令（`local[0]`）：

| 写入 | 动作 |
| --- | --- |
| `"1"` | `mtk_wcn_wmt_func_on(WMTDRV_TYPE_WIFI)`，`powered=1`（WMT 给 WiFi 功能上电，WLAN 驱动 probe/加载固件） |
| `"0"` | 关 P2P/AP 模式 → `mtk_wcn_wmt_func_off(WMTDRV_TYPE_WIFI)`，`powered=0` |
| `"S"` / `"P"` | 先确保上电 → `pf_set_p2p_mode(enable=1, mode=0)`（STA/P2P） |
| `"A"` | 先确保上电 → `pf_set_p2p_mode(enable=1, mode=1)`（SoftAP） |

- 谁写它：
  - `libhardware_legacy.so`（AOSP legacy WiFi HAL，`wifi_change_driver_state`）：
    字符串 `/dev/wmtWifi`、`WifiHW`、`Failed to open driver state control param (%s)`、
    `Failed to write driver state control param (%s)`、`enter -->%s`、`running`/`unloaded`。
    `wifi_load_driver`/`wifi_unload_driver`/`wifi_start_supplicant` 等日志串都在该库中；framework 的
    `WifiHW`/`wifi_set_power` 走这里 → 写 `/dev/wmtWifi` `"1"`/`"0"`（`running`→1、`unloaded`→0，
    由字符串+内核单字符协议推断；未逐条反汇编该库）。
  - `libwifitest.so`（工程测试）：`wifi_set_power` + `/dev/wmtWifi`，`Open "%s" failed`、
    `Set "%s" [%c] failed`、`<DBG> <ok> Set CMD[%03u] DATA[0x%08x]`（另一套测试命令，可能走 ioctl）。
  - `wmt_loader` 仅 `unlink("/dev/wmtWifi")`（§3.4）。
- `wpa_supplicant` 不打开 `/dev/wmtWifi`（其二进制里没有该串）；它用 `-Dnl80211` 通过
  `libnl`/netlink 操作 WLAN 驱动注册的 `wlan0`，控制 socket 是 `-g@android:wpa_wlan0` +
  `-O/data/misc/wifi/sockets`，配置在 `/data/misc/wifi/wpa_supplicant.conf`（首次从
  `/system/etc/wifi/*` 复制，init rc 里 `mkdir /data/misc/wifi`）。`wpa_cli` 走同一控制 socket。
- 因此链路是：**framework → libhardware_legacy → /dev/wmtWifi `"1"` → WMT func on(WIFI) →
  WLAN gen2 驱动 probe/加载固件、创建 wlan0 → framework 启动 wpa_supplicant(nl80211) →
  wpa_supplicant 控制 wlan0**。

### 5.2 WLAN 固件

- 原机 Image 字符串：`/etc/firmware/WIFI_RAM_CODE_` 与 `WIFI_RAM_CODE`，位于 `wlan_gen2`
  的日志 `[name:wlan_gen2&]%s:(INIT INFO)open file: %s` 附近 → 驱动打开
  `/etc/firmware/WIFI_RAM_CODE_<chip>`；本机对应 **`/etc/firmware/WIFI_RAM_CODE_6735`**
  （415,408 B，已提取）。
- 参考源码 `wlan/gen2/os/linux/gl_kal.c:133-200` `kalFirmwareOpen()` 用
  `filp_open("/vendor/firmware/" CFG_FW_FILENAME ...)`（`config.h:70` `CFG_FW_FILENAME="WIFI_RAM_CODE"`；
  其 `#elif defined(MT6628)` 分支会拼 `"_" + chip`）；**原机把路径换成了 `/etc/firmware/WIFI_RAM_CODE_`**
  （以 Image 字符串为准）。`kalFirmwareImageMapping()` 在 `gl_init.c:2399`（wlanProbe 内）调用。
- 还有 `/etc/firmware/wifi.cfg`（Image 字符串 `CFG_FILE: Read /etc/firmware/wifi.cfg`），
  本镜像无此文件（应为可选/默认值）。
- `WIFI_RAM_CODE_6735` 是 WLAN 固件（gen2 RAM code）；**不是** WMT/BT/GPS 的 patch。
  WMT/BT/GPS 的 patch 是 `ROMv2_lm_patch_*`（§4.3）。

---

## 6. BT 用户态链路

```
Bluetooth.apk (system/app/Bluetooth) 
  → libbluetooth_jni.so (app 内)
  → /lib/hw/bluetooth.default.so (AOSP BT stack HAL; 1,817,300 B)
      → dlopen("libbt-vendor.so")
  → /lib/libbt-vendor.so (13,872 B; MTK vendor 适配: mtk_bt_init/op/cleanup, init_uart...)
      → NEEDED libbluetooth_mtk.so
  → /lib/libbluetooth_mtk.so (26,144 B) / libbluetooth_mtk_pure.so (26,352 B)
      → open("/dev/stpbt")   ← 关键
      → 读 persist.mtk.wcn.combo.chipid 选择芯片/NVRAM（libnvram.so）
```

- `/dev/stpbt`（`stp_chrdev_bt.c`，major 192）：`BT_write()` 把 HCI 包写入 STP（BT task）；
  `BT_read()` 从 STP 取 HCI 事件。ioctl（`COMBO_IOC_MAGIC=0xb0`）：
  `COMBO_IOCTL_FW_ASSERT 0xc004b000`、`BT_IC_HW_VER 0xc004b001`、`BT_IC_FW_VER 0xc004b002`、
  `BT_HWVER 0xc004b003`。`libbluetooth_mtk*.so` 只 open/read/write，未发现这些 ioctl 立即数
  （可能由 `libbluetooth_hw_test`/其它路径使用）。
- `libbluetooth_mtk_pure.so` 的字符串有 `%s: Can't initialize/dev/stpbt`、`Find chip %x` 等，
  与 `_mtk` 版是同一套接口的两个变体（纯 HCI 透传 vs 带 NVRAM 校准）。
- `autobt`（22,444 B）NEEDED `liblog` + `libbluetooth_hw_test.so`；后者含
  `Send HCI reset command fails`/`Send set Tx power command fails`/`Receive HCI event`，
  是产测用 BT 硬件测试工具（走 `/dev/stpbt` 的 HCI，具体由 `libbluetooth_hw_test` 内部实现）。
- `libbluetooth_relayer.so`：`/dev/ttyMT%d`、`/dev/ttyGS2`，用于 BT 语音/VCOM 透传（不是 HCI 主通道）。
- **缺失项**：`/system/bin/bluetoothd` 在原镜像中不存在（`grep -a bluetoothd system.img` = 0；
  `/bin` 347 个条目里没有）。`init.mt6735.rc:1116` 却定义了 `service bluetoothd /system/bin/bluetoothd -n`。
  因此原机 BT 协议栈如何启动需要真机确认（可能是 ROM 裁剪/备份缺文件，或由别的机制启动
  `bluetooth.default.so`）。这是本次提取发现的一个**重要缺口**。
- 另：`/dev/btif` 节点由 MTK BTIF 驱动创建（ueventd 0600 system），用户态二进制里没搜到
  `/dev/btif`；内核 STP 的 BTIF 传输（`mtk_wcn_stp_open_btif()`）直接在驱动内部使用 BTIF 控制器，
  不走该字符设备（该节点可能是给 BTIF 调试/测试用）。

---

## 7. GPS / AGPS 用户态链路

```
gps.mt6737t.so (GPS HAL, /lib/hw/)
   ├─ socket  /data/gps_mnl/hal2mnld      ↔ mnld
   ├─ socket  /data/agps_supl/*           ↔ mtk_agpsd / wifi2agps
   └─ (HAL 自身不直接 open /dev/stpgps)
mnld (/system/xbin/mnld, 92,904 B)
   ├─ /dev/stpgps  (主 DSP 设备；日志 "dsp_dev(/dev/stpgps) : %s")
   ├─ 候选节点表（.rodata 0x16088 附近）：/dev/ttygserial、/dev/stpgps、/dev/gps
   ├─ /data/gps_mnl/*、/data/misc/gps/*、/data/nvram/md/NVRAM/CALIBRAT/EL6N_000（NVRAM 校准）
   └─ socket  /dev/socket/mnld
mtk_agpsd (/bin/mtk_agpsd, 1.6 MB; init: socket agpsd/agpsd2/agpsd3, user gps)
   └─ SUPL/AGPS 协议栈，/data/agps_supl/*
wifi2agps (/bin/wifi2agps; NEEDED libnl)
   └─ WiFi 扫描结果 → AGPS（libnl 监听/查询）
```

- `/dev/stpgps`（`gps/stp_chrdev_gps.c`，major 191）：`GPS_read/write` 收发 STP GPS task 数据；
  ioctl 用**裸小整数**（不是 `_IOWR` 编码）：`6`=COMBO hw ver、`7`=IC hw ver、`8`=IC fw ver、
  `9`=D1 efuse（0x10206198）、`10`=RTC low-power flag、`11`=co-clock flag、`12`=触发 WMT assert；
  `0`/`1` 被显式禁用（STP 由 WMT 统一控制）。
- `/dev/gps`（`gps/gps.c`，`mt3326-gps` 平台驱动，DTS `gps` 节点）：class `gpsdrv`、device `gps`，
  提供 `/sys/class/gpsdrv/gps/{pwrctl,suspend,state,pwrsave,status}`（`init.project.rc` 里
  chown gps:gps）。原机 Image 里 `mt3326`/`gpsdrv` 字符串存在 → built-in。
  mnld 的候选表同时含 `/dev/gps` 与 `/dev/stpgps`，实际打开顺序未逐条反汇编确认（§9）。
- `gps.mt6737t.so` 导出 `gps__get_gps_interface`、`agps_*`、`mtk_gps_*`、`mtk_gps_epo_*` 等；
  与 framework 的 `gpsd` 交互走 HAL；`mtk_agpsd` 与 `mnld` 用 `/data/agps_supl/{agps_to_mnl,mnl_to_agps}` socket。
- `wifi2agps` 依赖 `libnl.so`；`mtk_agpsd` 依赖 `libcrypto/libssl/libicuuc/libnetd_client` 等。

---

## 8. 内核接口点汇总

| 用户态 | 节点 | 内核驱动 | 下游 |
| --- | --- | --- | --- |
| `wmt_loader` | `/dev/wmtdetect` | `common_detect/wmt_detect` + `sdio_detect` + `wmt_detect_pwr` | GPIO/BGF_EINT、PMIC/SDIO 电源、SoC chipid（`PLATFORM_SOC_CHIP`） |
| `6620_launcher`、`stp_dump3`、`6620_wmt_lpbk`、`6620_wmt_concurrency` | `/dev/stpwmt` | `common_main/linux/wmt_dev` + `core/wmt_core/wmt_ctrl/wmt_lib` | STP（本机 BTIF）↔ connsys；`filp_open` 读 `/system/etc/firmware/{WMT_SOC.cfg,ROMv2_lm_patch_*}` |
| `libhardware_legacy`、`libwifitest` | `/dev/wmtWifi` | `wlan/wmt_chrdev_wifi` | `mtk_wcn_wmt_func_on/off(WIFI)` → WLAN gen2 probe/固件 |
| `libbluetooth_mtk*` | `/dev/stpbt` | `common_main/linux/stp_chrdev_bt` | STP BT task ↔ connsys BT |
| `mnld` | `/dev/stpgps`、`/dev/gps`、`/sys/class/gpsdrv/gps/*` | `gps/stp_chrdev_gps`、`gps/gps` | STP GPS task ↔ connsys GPS；GPS 电源/状态 sysfs |
| FM 应用/JNI | `/dev/fm` | `fmradio/`（MT6627） | FM 芯片；读 `/etc/firmware/mt6627/*` |
| `wpa_supplicant` | `wlan0` + netlink（nl80211） | `wlan/gen2`（`gl_cfg80211`） | WLAN 固件 `/etc/firmware/WIFI_RAM_CODE_6735` |
| —（内核内部） | — | `mtk_wcn_stp`（BTIF/SDIO/UART） | BTIF 控制器（`btif@1100c000`）→ connsys |

`WMT_SOC.cfg`（内核 `wmt_conf_read_file()` 在 chip type=SOC 时读
`/system/etc/firmware/WMT_SOC.cfg`；原机 Image 字符串确认前缀是 `/system/etc/firmware/`，
参考源码写的是 `/vendor/firmware/`——以原机为准）。内容：

```
coex_wmt_ant_mode=1
wmt_gps_lna_pin=0
wmt_gps_lna_enable=0
co_clock_flag=1
```

对应 `wmt_conf.c` 的 `CHAR(coex_wmt_ant_mode)`、`CHAR(wmt_gps_lna_pin)`、
`CHAR(wmt_gps_lna_enable)`、`CHAR(co_clock_flag)`。

---

## 9. 遗留不确定点 / 需真机验证

1. **ioctl `0x8004a01c`（`_IOR(0xa0,28,int)`）**：参考源码 `wmt_dev.c` 没有 nr=28；
   launcher 在公共段调用它，返回 0 时打 `no supported always power on` 且不创建 `pwr_on_conn`
   线程，非 0 时才创建（线程用 `LPBK_POWER_CTRL` 给 connsys 上电）。**返回值的正反语义与
   原机内核实现未知**，需反汇编原机 `Image` 或真机抓 ioctl 才能确认。它决定「connsys 是否由
   内核自动上电 / 还是由 launcher 的线程上电」。
2. **`WMT_PATCH_INFO` 结构 / `addRess`**：按参考源码 `{u32 dowloadSeq; u8 addRess[4]; u8 patchName[256]}`；
   launcher 写 `addRess[0]=0`、后 3 字节取自文件 0x19..0x1b。原机内核结构是否完全一致、`addRess`
   是否被使用，未确认（参考源码仅打日志）。
3. **原机内核 vs 参考源码差异**：已确认至少 4 处——WLAN 固件路径（`/etc/firmware/WIFI_RAM_CODE_`
   vs `/vendor/firmware/WIFI_RAM_CODE`）、WMT 配置路径（`/system/etc/firmware/` vs `/vendor/firmware/`）、
   ioctl nr=28（`0x8004a01c`）、`WMT_IOCTL_PORT_NAME`(nr=20) 在参考源码 switch 中无 case。因此凡参考源码推断的 ioctl 行为（尤其 `SET_STP_MODE` 位域、`GET_CHIP_INFO`、
   `SET_PATCH_*`）**应在原机 Image 或真机上复核**。
4. **`bluetoothd` 缺失**：`system.img` 无 `/system/bin/bluetoothd`，init rc 却启动它；需真机确认
   BT 是否可用/由谁启动协议栈（也可能是备份裁剪）。
5. **`mnld` 实际打开的节点**：候选表含 `/dev/ttygserial`、`/dev/stpgps`、`/dev/gps`；日志字符串
   显示 `dsp_dev(/dev/stpgps)`，但 `/dev/gps`（mt3326-gps）与 `/sys/class/gpsdrv/gps/*` 也 chown
   给 gps，实际分工（数据 vs 电源控制）未逐条反汇编确认。
6. **`/dev/wmtWifi` 的 unlink 动机**：`wmt_loader` 在 `SET_CHIP_ID` 后 `unlink("/dev/wmtWifi")`，
   推测是清掉 init 的静态 `mknod` 让 ueventd 用驱动 `device_create` 的节点重建；未在真机验证。
7. **`libhardware_legacy` 写 `/dev/wmtWifi` 的确切负载**：内核 `WIFI_write` 只看首字符
   `'0'/'1'/'S'/'P'/'A'`；该库字符串是 `running`/`unloaded`，推测映射到 `"1"`/`"0"`，未逐条反汇编。
8. **`stp_dump` 服务定义**：`init.mt6735.rc` 有 `start stp_dump`/`stop stp_dump`，但 ramdisk 里
   没找到 `service stp_dump` 定义（可能被裁剪或由其它 rc 提供）；`stp_dump3` 二进制本身存在且用
   `/dev/stpwmt` + `/data/misc/stp_dump/`。
9. **FM**：`mt6627` 固件确认是 FM 用（内核字符串
   `/etc/firmware/mt6627/mt6627_fm_v{1..5}_{patch,coeff}.bin`）；`v1` 有内容、`v2..v5` 为空占位。
   本机 FM 是否真用 MT6627（而非 SoC 内建 FM）未在 DTS 里找到独立节点，需真机确认。
10. **`wmt_loader` 的 `DO_SDIO_AUDOK`/`0x6630` 分支**：本机 SOC 流程不会走到；仅记录。

---

## 10. 关键地址/偏移索引（便于复核）

| 对象 | 位置 | 内容 |
| --- | --- | --- |
| `wmt_loader` main | 0x9a4 | 检测/属性/上电/模块 init 流程 |
| `wmt_loader` `do_module_init` | 0x10f8 | ioctl 0x80047705 / 0x80047704 |
| `wmt_loader` chipid 有效表 | .rodata 0x3600（19×u32） | 0x6620…0x279 |
| `wmt_loader` 字符串 | 0x2a58 `/system/lib/modules/`；0x2a7c-0x2ae3 死串；0x2b85 `/dev/wmtdetect`；0x2bba `persist.mtk.wcn.combo.chipid`；0x2dff `/dev/wmtWifi`；0x2e31/0x2e68/0x2e7d proc 节点；0x2ea7 `service.wcn.driver.ready` | |
| `6620_launcher` main | 0x1144 | 等 property、开 `/dev/stpwmt`、chipid、分支、公共段 |
| `6620_launcher` `pwr_on_conn` | 0x2280 | ioctl 0x4004a007 |
| `6620_launcher` `get_chipid` | 0x231c | 属性 / 0x8004a016 / 写回属性 |
| `6620_launcher` `coredump` | 0x249c | 0x4004a018 |
| `6620_launcher` `srh_patch` | 0x2740 | 扫描 patch 文件、0x8004a00c/0x4004a00e/0x4004a00f |
| `6620_launcher` `setup_uart` | 0x2d58 | termios |
| `6620_launcher` 命令表 | .data 0x8388（11 项） | baud×7 + open_stp/close_stp/rst_stp/srh_patch |
| `6620_launcher` 默认模式/ant 表 | .data 0x8064/0x8170/0x827c | chipid 0x6620/0x6628/0x6630，mode=1，ant 文件名 |
| `6620_launcher` 全局 | 0x83e0 stp_mode；0x83e4 tty_fd；0x83e8 wmt_fd；0x83f8 patch 目录缓冲；0x84f8 tty 名；0x8808 WMT.cfg 名；0x8910 命令读缓冲；0x8a10 patch 文件路径 | |
| `ROMv2_lm_patch_*` | 0x16 大端 u16 版本 0x8a00；0x18 patchInfo | 见 §4.3 表 |

---

*生成时间：2026-12-16；工具：debugfs 1.47.0、Python 3.11.18、pyelftools、capstone 5.0.7。*
