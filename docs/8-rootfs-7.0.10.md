# 8 · rootfs 集成成果：7.0.10 移植的用户态包、源码与包清单

- 日期：2026-12-19
- 分支：v168-ci `rootfs-7.0.10`（不改动 `main`）；配套内核分支：kernel `v168-7.0.10`
- 来源：已在 V168 实机跑通的第三方 7.0.10 移植（`v168-linux-port`）
- 内容入口：[`rootfs/README.md`](../rootfs/README.md)（总览）、
  [`rootfs/packages/README.md`](../rootfs/packages/README.md)（包清单/包集）、
  [`rootfs/initramfs/README.md`](../rootfs/initramfs/README.md)（生产 initramfs）

## 1. 提交了什么

本分支在 `rootfs/` 下归档**除摄像外**的全部用户态成果（源文件，不含编译产物与个人数据）：

| 目录 | 内容 | 规模 |
| --- | --- | --- |
| `rootfs/userspace/` | 自研用户态源码/脚本/systemd 单元/驱动与网络配置/音频 UCM 等 | 104 个文件 |
| `rootfs/gnss/` | GPS/GNSS 用户态实现：`mnl-re/`（自写 `mnld-lite`、ABI 桥 `libsoftfpmath/libbionicthr/libbionicshim`、`v168-nmea-fanout`、NVRAM 种子提取、逆向/构建脚本）、`90-v168-gnss.rules`、部署 README | 44 个文件（42 源码/脚本 + udev 规则 + README） |
| `rootfs/initramfs/` | 出机用的生产 initramfs：`init` + `opt/` 供给脚本/单元 | 23 个文件 |
| `rootfs/packages/` | 出机 rootfs 的 dpkg 清单（622 包）、apt 手工包列表、3 套可安装包集 | 3 个 bundle（NM 68 debs、BlueZ 21 debs、wpa 单包） |

## 2. 出机用户态栈（对应内核 `v168-7.0.10` 的驱动）

| 子系统 | 内核侧（kernel `v168-7.0.10`） | 用户态（本分支） |
| --- | --- | --- |
| 显示/Weston | DRM mediatek + NT35521 面板 + DSI/PHY/OVL/IOMMU/CMDQ | `v168-weston.service`、`99-v168-touch.rules`、面板 modprobe/modules-load、`autologin.conf` |
| 音频 | ASoC MT6735 AFE + MT6328 codec + V168 machine driver | UCM2 `MediaTek/mt6735-mt6328`、`v168-volumed.py`、`audio-*.sh`、`pcmplay/ctldump/tfadump` |
| WiFi | CONNSYS WMT/STP + gen2 WLAN（`mtk_stp_wmt_soc`/`mtk_wmt_wifi_soc`） | `v168-wmt-launcher`（C，WMT 补丁下载）、`wmt-up`（C，HIF 配置）、`v168-wmt.service`+`v168-wmt-up.sh`、NetworkManager 包集+配置、wpa_supplicant |
| 蓝牙 | STP BT + HCI 桥（`mtk_stp_bt_soc`） | BlueZ 5.82 包集、`v168-bt.service`+`v168-bt-up.sh`、`btup.c` |
| GNSS | `gnss-mtk-connsys`（CONNSYS GNSS） | `v168-gnssd.service`+pipeline/setup、`v168-wmt-gps`（C）、gpsd/GeoClue |
| （GNSS 特殊方案） | `drivers/gnss/mtk-connsys.c` 只是 `/dev/gnss0` 字节搬运 + WMT/STP 上电（`WMTDRV_TYPE_GPS`）；DT 节点 `gnss` 必须放根下、外部 LNA=GPIO61+VCN28 | **协议在闭源 `libmnl.so`**：`/opt/armhf` armhf glibc 运行时 + 自带 loader + `LD_PRELOAD` 三个 ABI 桥 + 自写 `mnld-lite-proxy`（proxy 模式）`|` 静态 `v168-nmea-fanout` → socket(GeoClue)/pty(gpsd)；全部源码/步骤见 [`rootfs/gnss/README.md`](../rootfs/gnss/README.md) |
| 电源/电池/热 | `mt6328_battery`、`ncp1854_charger`、`auxadc_thermal`、`mtk_wdt`、`pstore` | `v168-battguard`+unit、`install-power.sh`/`verify-power.sh`、`v168-watchdog.conf`、`v168-powerkey.conf` |
| 输入/传感器 | `mtk-kpd-mt6735` + 上游 goodix touch + `mc3230` | `v168-keyd`（C）、`keys-*.sh`、`61-v168-sensors.rules` |
| USB/adb/日志 | `musb` mediatek + `f_fs` + `tphy` | `v168-gadget`、`v168-usb-manager`、`v168-adb2`、`v168-usb-watch2`、adbd 34.0.5+`adbd-pollshim`、`v168-console`、`v168-klog`、`v168-watch`/`v168-trail`/`v168-devsnap` 等 |
| 视频编解码 | `mtk-vcodec-mt6735`（VDEC/VENC 寄存器级） | `userspace/vdec/vdec-probe.c`（验证工具） |
| 摄像 | **未纳入（WIP）**：`mtk-seninf`、`imx219`、`clk-v168-sensor-mclk`、flash LED、DTS 摄像节点 | **未纳入**：`v168-preview`、camera modules-load 等 |

## 3. 与当前 64 位启动路线（shim）的关系

`rootfs/` 里的 `initramfs/init` + `initramfs/opt/` 正是按 shim 路线设计的：
`boot.img` 由 `docs/7` 的 `zimage64/mkzimage64` + `bootimg.py` 打包，cmdline 走 DTB 的
`zimage64,cmdline-override`，initramfs 位置走 `/chosen/linux,initrd-start/end`；
内核起来后 `init` 找 userdata 上的 rootfs 镜像（`/mnt/data/local/tmp/v168-rootfs.img` 等）
并 `switch_root` 到 Debian。

配套内核 `v168-7.0.10` 提供这些单元/工具依赖的全部驱动与 DTS：

- 干净构建验证（VM，`O=` 出树构建 + `make modules`）：
  `v168_defconfig`（不含摄像符号）→ `Image` **23,480,328 B**、`mt6735-v168-min.dtb` **27,883 B**、
  **117** 个 `.ko`（含 `mtk_stp_wmt_soc.ko`/`mtk_stp_bt_soc.ko`/`mtk_wmt_wifi_soc.ko`/
  `gnss-mtk-connsys.ko`/`goodix_ts.ko`/`mt6328_battery.ko`/`ncp1854_charger.ko`/
  `mtk-kpd-mt6735.ko`/`panel-v168-nt35521.ko` 等），0 error。
- 内核分支按子系统拆成 11 个提交（DTS/defconfig、core+DVFS、DRM、USB、SoC+MFD、ASoC、
  power/thermal、input/IIO、VCDEC/VENC、CONNSYS+GNSS、watchdog/pstore），基线为
  Linux 7.0.10（分批 6 个提交）。

## 4. 未纳入 / 待后续

1. **摄像**（主线工作仍进行中）：`v168-preview` 与摄像内核改动等定型后再提交。
2. **闭源件**：WMT/WiFi/BT/GNSS 固件（原厂 Android `/system/etc/firmware` 提取，不重分发）、
   GNSS 闭源 `libmnl.so` / 原厂 `mnld` 二进制、rootfs 镜像本身（1.3 GB）。
3. **个人数据**：WiFi SSID/PSK 已在示例档案中替换为 `example-ssid*` / `<WIFI_PSK>`；
   主机侧脚本中的本机路径已剔除；SSH 密钥/token 不在仓库内。

## 5. 快速验收

按 `rootfs/README.md` §"从零复现 rootfs" 装好包与覆盖层后，设备上：

```sh
systemctl --failed
systemctl is-active v168-wmt v168-wmt-launcher v168-bt v168-battguard v168-keyd \
    v168-session-guard v168-usb-manager v168-console v168-klog v168-weston
nmcli device status ; hciconfig | head -3 ; cat /proc/asound/cards
```
