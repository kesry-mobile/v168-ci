# artifacts/wmt — 提取产物清单

来源：`android/system.img`（ext4，根即 Android `/system`）与 `v168-ci/artifacts/boot/ramdisk.bin`（init rc）。
提取工具：`debugfs`（按路径 `dump`），脚本 `temp/wmt-userspace-b/extract.py`；SHA-256 为本目录文件实测值。

- 文件数：**64**（`system.img` 52 个 + ramdisk init rc 5 个 + analysis 脚本 7 个）
- 总大小：**6,649,889 字节（6.34 MiB）**
- 未提取：modem 相关（`modem_*`/`dsp_*`/`catcher_*`/`fsm_*`/`em_filter_*`/`boot_3_3g_n.rom`）与其它无关大文件；`/system/lib/modules/` 在原镜像中不存在，见 `modules/README.md`。


## firmware/

| 产物（相对 `artifacts/wmt/`） | 来源 | 大小 (B) | SHA-256 | 用途 / 说明 |
| --- | --- | ---: | --- | --- |
| `firmware/ROMv2_lm_patch_1_0_hdr.bin` | `/etc/firmware/ROMv2_lm_patch_1_0_hdr.bin` | 128816 | `cda803816b9480e2d4d24974107d13ec5d5ebd41f7141ee128d5194633fd330e` | WMT 固件 patch（consys/BT/GPS/FM；launcher 按 ROMv2_lm_patch* 匹配，内核经 STP 下发） |
| `firmware/ROMv2_lm_patch_1_1_hdr.bin` | `/etc/firmware/ROMv2_lm_patch_1_1_hdr.bin` | 62804 | `8de6f9c3e54d6c08cde48f22881c30f335b8dcf754885eabf5acec285dc8b527` | WMT 固件 patch（同上；patchInfo=0x21 → 序号 1，1_0 为序号 2） |
| `firmware/WIFI_RAM_CODE_6735` | `/etc/firmware/WIFI_RAM_CODE_6735` | 415408 | `47c3035be34350ffff1b487c149593ceb2c5330b46fa0b8928c719ba234dad94` | WLAN gen2 固件：内核 gl_kal 打开 /etc/firmware/WIFI_RAM_CODE_6735 |
| `firmware/WMT_SOC.cfg` | `/etc/firmware/WMT_SOC.cfg` | 80 | `cea0a94b8a88e9c24e6835446ebc3106d7b100c3709ea98e8bb7368689c8a2b5` | WMT 配置：内核 wmt_conf_read_file 读 /system/etc/firmware/WMT_SOC.cfg（SOC 流程）；launcher 的 WMT.cfg 不是它 |
| `firmware/mt6627/mt6627_fm_v1_coeff.bin` | `/etc/firmware/mt6627/mt6627_fm_v1_coeff.bin` | 1092 | `d32f4a16b35f950ed1a57f2ae88f77ac4b5674d5c4210b65f6fe7912901fd8db` | FM 系数 |
| `firmware/mt6627/mt6627_fm_v1_patch.bin` | `/etc/firmware/mt6627/mt6627_fm_v1_patch.bin` | 1028 | `ba35c74d26660729caf83b41a567e700f633b6c99384dfa6cbb3c17ceb767e26` | FM patch |
| `firmware/mt6627/mt6627_fm_v2_coeff.bin` | `/etc/firmware/mt6627/mt6627_fm_v2_coeff.bin` | 2 | `6c179f21e6f62b629055d8ab40f454ed02e48b68563913473b857d3638e23b28` | FM 系数（2 字节占位） |
| `firmware/mt6627/mt6627_fm_v2_patch.bin` | `/etc/firmware/mt6627/mt6627_fm_v2_patch.bin` | 0 | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` | FM patch（空占位） |
| `firmware/mt6627/mt6627_fm_v3_coeff.bin` | `/etc/firmware/mt6627/mt6627_fm_v3_coeff.bin` | 0 | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` | FM 系数（空占位） |
| `firmware/mt6627/mt6627_fm_v3_patch.bin` | `/etc/firmware/mt6627/mt6627_fm_v3_patch.bin` | 0 | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` | FM patch（空占位） |
| `firmware/mt6627/mt6627_fm_v4_coeff.bin` | `/etc/firmware/mt6627/mt6627_fm_v4_coeff.bin` | 0 | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` | FM 系数（空占位） |
| `firmware/mt6627/mt6627_fm_v4_patch.bin` | `/etc/firmware/mt6627/mt6627_fm_v4_patch.bin` | 0 | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` | FM patch（空占位） |
| `firmware/mt6627/mt6627_fm_v5_coeff.bin` | `/etc/firmware/mt6627/mt6627_fm_v5_coeff.bin` | 0 | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` | FM 系数（空占位） |
| `firmware/mt6627/mt6627_fm_v5_patch.bin` | `/etc/firmware/mt6627/mt6627_fm_v5_patch.bin` | 0 | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` | FM patch（空占位） |

## bin/

| 产物（相对 `artifacts/wmt/`） | 来源 | 大小 (B) | SHA-256 | 用途 / 说明 |
| --- | --- | ---: | --- | --- |
| `bin/6620_launcher` | `/bin/6620_launcher` | 31256 | `e4b899d264ee3b80d11ae6afd3ccbde4ab7ec151e963a021667db69abf38cfd9` | conn_launcher：WMT 固件下发/STP 启动 |
| `bin/6620_wmt_concurrency` | `/bin/6620_wmt_concurrency` | 18008 | `ecc7ec88368fe18af645c8796c34dfa8a2755872bd1120ad09699b21ec88feb6` | WMT 并发测试/控制工具 |
| `bin/6620_wmt_lpbk` | `/bin/6620_wmt_lpbk` | 17920 | `1988fbe82038afe586c0df558bcabdfbe68a215d0dd7bbd62226f7a51698cbd5` | WMT 回环测试工具 |
| `bin/autobt` | `/bin/autobt` | 22444 | `c07de248cd91b7e5d3a8c1ba495759538ddcae5bfe5a64d8752e356a8375a805` | BT 自动测试/初始化工具 |
| `bin/hostapd` | `/bin/hostapd` | 396500 | `189454fac85ebfe71b176c358a7ceb32c06453b3f582aac6830ed454ffc43762` | WiFi 热点守护进程 |
| `bin/hostapd_cli` | `/bin/hostapd_cli` | 38460 | `156178c5f03919173132dd6b29e2c542af0371c593e8f955cf6d233008d482c1` | hostapd 控制客户端 |
| `bin/mnld` | `/xbin/mnld` | 92904 | `d51970585b1c5f0520475d4ec003a278eafda51130375789a5ff46fcefcfde4c` | MTK GPS MNL 守护进程 |
| `bin/mtk_agpsd` | `/bin/mtk_agpsd` | 1596312 | `a77ad4243109c4c2beba64db7e09e27d6090b4a517641f9b74737845346e15e3` | AGPS 守护进程 |
| `bin/stp_dump3` | `/bin/stp_dump3` | 30252 | `5dc0f391319de7ac8b241575ac61471e51c91734c49fae55366250eceb07387d` | STP 调试/抓取工具 |
| `bin/wifi2agps` | `/bin/wifi2agps` | 22016 | `73df29c3f40a2aa29adcda30d8f1b04626aa5fabbe0b9efd4179b20785ff3ebb` | WiFi→AGPS 桥接 |
| `bin/wmt_loader` | `/bin/wmt_loader` | 17968 | `4def1aaad2f0dd032fbd309496992da02412971aedd8627423eb1541e9ca5838` | WMT loader（开机加载固件） |
| `bin/wpa_cli` | `/bin/wpa_cli` | 80336 | `44c4fbdcd2f441b0b823ad2b3e351dbe6b645e648375d073014866b71db588be` | wpa_supplicant 控制客户端 |
| `bin/wpa_supplicant` | `/bin/wpa_supplicant` | 1125608 | `421675d1e87657c6235d1962dd71a24e5b971f16fe61fe6e652ceb3182b8a762` | WiFi supplicant |

## lib/

| 产物（相对 `artifacts/wmt/`） | 来源 | 大小 (B) | SHA-256 | 用途 / 说明 |
| --- | --- | ---: | --- | --- |
| `lib/bluetooth.default.so` | `/lib/hw/bluetooth.default.so` | 1817300 | `ab8bb79a5e1a008540e9451e926fdfe02cfe680deae399f0808eef2dbe5d7e06` | AOSP BT 协议栈 HAL（加载 libbt-vendor.so） |
| `lib/gps.mt6737t.so` | `/lib/hw/gps.mt6737t.so` | 87816 | `43e22e0c67bff9a74730e17ec8432a2467226283f2a582bb7e2792fbbfbd5a0d` | GPS HAL |
| `lib/libbluetooth_hw_test.so` | `/lib/libbluetooth_hw_test.so` | 26112 | `d040e81efd0da667f79b78ae90ea652149ad72ab2e0320f2973af55fbbf926ae` | BT 硬件测试库（autobt 依赖） |
| `lib/libbluetooth_mtk.so` | `/lib/libbluetooth_mtk.so` | 26144 | `326f7de6d00bc5be24407f7d5c4fdeb47bef8f0123d3159184b9c72dbd37028a` | MTK BT vendor 库：打开 /dev/stpbt，经 STP BT 通道收发 HCI |
| `lib/libbluetooth_mtk_pure.so` | `/lib/libbluetooth_mtk_pure.so` | 26352 | `20044974f8bd2a0d61b1bf16167a0d74e7f3b574a13801d1c6ae1df3ca0aac0a` | MTK BT vendor 库（pure 版）：同样打开 /dev/stpbt |
| `lib/libbluetooth_relayer.so` | `/lib/libbluetooth_relayer.so` | 17920 | `d1f02e04b0103684dbcf1a4ae680f8eb228786411c954789824151f19e3db0dd` | BT relayer：VCOM/ttyMT 透传 |
| `lib/libbt-vendor.so` | `/lib/libbt-vendor.so` | 13872 | `15d85693064b86631692372b269c3aaa612f315dc6063be18c871b8f6f2beef3` | BT vendor 库（bluetoothd 加载） |
| `lib/libem_bt_jni.so` | `/lib/libem_bt_jni.so` | 26356 | `eca225fb393016cbc23568a05f47b29488438f0a62b662df9c92761fd2ad92db` | 工程模式 BT JNI |
| `lib/libem_wifi_jni.so` | `/lib/libem_wifi_jni.so` | 55344 | `ce8a8f10b3ecb96aeb22542dea60ea1073cf1af540a74dcb5af316ab44b8ad7b` | 工程模式 WiFi JNI |
| `lib/libfmcust.so` | `/lib/libfmcust.so` | 13856 | `f0c8f97b83c0d7a6e7bd7468cd3e83c26d7fe6fa6ec9b739bcc690dea4a00290` | FM 客户参数库 |
| `lib/libhardware_legacy.so` | `/lib/libhardware_legacy.so` | 30244 | `f81ed4a701d563a4365e5c0fcbe890c69662f5d0b09db87f1665089a0958544d` | legacy WiFi HAL：wifi_change_driver_state 写 /dev/wmtWifi（1/0） |
| `lib/libviagpsrpc.so` | `/lib/libviagpsrpc.so` | 104484 | `9bd64aa66e60057b5dad00de01961b98a6c7b362068c3b7b18e39f9ae180778c` | ViaGPS RPC（GPS 相关） |
| `lib/libwifi-service.so` | `/lib/libwifi-service.so` | 125256 | `75ca45dcaa9eaaea740c50cf227f882ebf469741eb970d184d398ea539e27d83` | framework wifi-service 本地库 |
| `lib/libwifitest.so` | `/lib/libwifitest.so` | 26372 | `8a16460ef05b273e260ad68e934249db1f9f7fda2f748d5e383bfb933cd80241` | WiFi 测试库 |
| `lib/libwpa_client.so` | `/lib/libwpa_client.so` | 22016 | `ccb4440e6dd8ad5b626fa492e6258c8914f9fd6120c06b5396ebd669128caa9b` | wpa 控制客户端库 |

## etc/

| 产物（相对 `artifacts/wmt/`） | 来源 | 大小 (B) | SHA-256 | 用途 / 说明 |
| --- | --- | ---: | --- | --- |
| `etc/agps_profiles_conf2.xml` | `/etc/agps_profiles_conf2.xml` | 15885 | `8bb673609801c1fb7fd494906204fb24d042abf854be8d7b006f53dd8bed2979` | AGPS 配置 |
| `etc/bluetooth/auto_pair_devlist.conf` | `/etc/bluetooth/auto_pair_devlist.conf` | 1566 | `e108a14eda22c69b36cc02d8a7f64344ed5afe5d0a63550bd09fc245ee9bf872` | BT 自动配对设备列表 |
| `etc/bluetooth/bt_did.conf` | `/etc/bluetooth/bt_did.conf` | 2618 | `a15c6a00e70b363480d1587a6ec5f520590e035c69fc0893992252742249b131` | BT DID |
| `etc/bluetooth/bt_stack.conf` | `/etc/bluetooth/bt_stack.conf` | 9241 | `a8a81caf07550e785086912f292eb5ba6af754e5a7df091fa0359408c8bcc973` | BT 协议栈配置 |
| `etc/bluetooth/bt_stack.conf.debug` | `/etc/bluetooth/bt_stack.conf.debug` | 1837 | `007c7f8e38f933e1aacc4cf5c30c77976752dd2f8e9a64ffdc0508d4a7893d90` | BT 协议栈配置（debug） |
| `etc/bluetooth/bt_stack.conf.sqc` | `/etc/bluetooth/bt_stack.conf.sqc` | 1838 | `0523d96073759390f5accb682b39d003e130c03d0a859750804e881fcca8f681` | BT 协议栈配置（sqc） |
| `etc/mt6627_fm_cust.cfg` | `/etc/fmr/mt6627_fm_cust.cfg` | 345 | `d6457a1ccf5171cabf57c9988c88e9900a96e444a36bef8491c063fdbd1fd33c` | FM 客户配置 |
| `etc/ramdisk-init/factory_init.project.rc` | `ramdisk: factory_init.project.rc` | 1851 | `6168906fdbfe2fbdb5ff1601dc14f4e4ebd610258e9641de46390a68a990aa70` | 工厂模式 init rc：wmtLoader/conn_launcher 服务、/dev/stp* mknod、未注释的 insmod mtk_wmt_detect.ko |
| `etc/ramdisk-init/init.freeme.rc` | `ramdisk: init.freeme.rc` | 692 | `f474d0af4171f8e5c75537d61d017afe2d44beb5ef9c5b218a7386f390ec3d39` | Freeme 定制 init rc |
| `etc/ramdisk-init/init.mt6735.rc` | `ramdisk: init.mt6735.rc` | 44541 | `dd589b1c94b9af3c6e36c6fc6cd622f8ddbcdfb85d0eabaa53616f2d3a0e69dc` | 主 init rc：wpa_supplicant/p2p_supplicant/agpsd/wifi2agps/mnld/bluetoothd 服务，/dev/fm，start/stop stp_dump |
| `etc/ramdisk-init/init.project.rc` | `ramdisk: init.project.rc` | 4933 | `67479a112f862f20e73a70b0aba44e937433f11629600915eca7d34b61e2401b` | 正常启动 init rc（被 init.mt6735.rc import）：wmtLoader/conn_launcher 服务、/dev/wmtWifi mknod；insmod 全注释 |
| `etc/ramdisk-init/init.rc` | `ramdisk: init.rc` | 25339 | `ab3142f28f3091938156f70664fd9f7b7b174441a6f220af1cd79970aebc8631` | AOSP init.rc（BT/WiFi 相关目录与权限） |
| `etc/wifi/p2p_supplicant_overlay.conf` | `/etc/wifi/p2p_supplicant_overlay.conf` | 115 | `21d030d7722662089d9e78eb7a1d7d1aec9b5c68e7c3a6a583280721733fcb3f` | P2P overlay |
| `etc/wifi/wpa_supplicant.conf` | `/etc/wifi/wpa_supplicant.conf` | 305 | `119857c7f3e5dedff458c82810806f133d19621d128c2c564966b577631d9604` | wpa_supplicant 主配置 |
| `etc/wifi/wpa_supplicant_overlay.conf` | `/etc/wifi/wpa_supplicant_overlay.conf` | 87 | `24f09b918ff2a2b4496c28fb86c4c5fa130aead97ed4ea4f71b0b948764d10a4` | wpa_supplicant overlay |

## analysis/

| 产物（相对 `artifacts/wmt/`） | 来源 | 大小 (B) | SHA-256 | 用途 / 说明 |
| --- | --- | ---: | --- | --- |
| `analysis/README.md` | `本次分析脚本说明` | 2159 | `f6bfd6b4836bd55024409656b2752008eef5871602b74bdc970823ca623c9e71` | 复现脚本清单与用法 |
| `analysis/d2.py` | `本次分析脚本` | 2294 | `7472a35270d450258899e79d8810caf0e11ca4269d3829b8123e7909cd3fcd93` | 按地址区间反汇编（跳过内联跳转表/literal pool） |
| `analysis/disasm.py` | `本次分析脚本` | 6322 | `10690abcb8143515de9cdfac4cef11aeae53958feb4a2b905defa77d2998d206` | Capstone 反汇编 + exidx 函数边界 + PLT/字符串/GOT 标注 |
| `analysis/elfinfo.py` | `本次分析脚本` | 2008 | `d09eb159eb84dae56d2cc036b206296a7463c9f89bf638e1842224808c663738` | ELF 头/依赖/动态符号解析 |
| `analysis/extract.py` | `本次分析脚本` | 5840 | `a88bd2229f98f2ddc303eaacfb9422c03188c9b98f5561f3ff39a90ea37aafff` | 按清单 debugfs dump + sha256 |
| `analysis/strings.py` | `本次分析脚本` | 524 | `945778070f34ff1e267dd454aec8747b5779ee915821bb9d795fba40fc1fbc1c` | ASCII 字符串提取 |
| `analysis/walk.py` | `本次分析脚本` | 891 | `b1fec1d9ee4349ddabb679aaffaaf3fb687bc0d4870e7bfc8e507ad9c272af5f` | debugfs 递归遍历 system.img |

## 附：本目录文档

| 文件 | 说明 |
| --- | --- |
| `FILES.md` | 本清单 |
| `REPORT.md` | WMT/BT/GPS/WiFi 用户态逆向与内核接口分析 |
| `modules/README.md` | 为什么没有 `.ko`/vermagic，原机模块加载真相 |

