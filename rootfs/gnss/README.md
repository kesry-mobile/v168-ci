# rootfs/gnss —— GPS/GNSS 用户态实现（"奇特"的 CONNSYS + 闭源库方案）

V168 的 GNSS 不是常见的那种"串口吐 NMEA 的模块"。它位于 **CONNSYS**（和 WiFi/BT 同一块），
内核只做**上电 + 原始字节搬运**，真正的 MNL 协议/DSP 固件下载/NMEA 生成都在 MTK 的
**闭源 Android 库 `libmnl.so`** 里。本目录归档让这套东西在主线 Debian 上跑起来的全部
用户态源码、脚本与部署说明。配套内核驱动/设备树在 kernel 仓库 `v168-7.0.10` 分支
（`drivers/gnss/mtk-connsys.c`、`Documentation/devicetree/bindings/gnss/mediatek,connsys-gnss.yaml`、
`arch/arm64/boot/dts/mediatek/mt6735-v168-min.dts` 的 `gnss` 节点与 `gps_lna` pinctrl、
`CONFIG_GNSS_MTK_CONNSYS=m`）。

## 1. 为什么说方法"奇特"（读主工程 docs/27、docs/28 后的要点）

| 层 | 事实 |
| --- | --- |
| 物理位置 | 接收机在 **CONNSYS**（与 WiFi/BT/FM 共用 MT6625 combo），不是独立芯片，没有 AP 可见的寄存器窗口/中断 |
| 内核↔固件 | **STP over BTIF**，任务通道 `GPS_TASK_INDX = 2`；上电 = WMT 服务 `mtk_wcn_wmt_func_on(WMTDRV_TYPE_GPS=2)` |
| 内核驱动 | `drivers/gnss/mtk-connsys.c` 是**标准 GNSS 子系统驱动**：`/dev/gnss0`，`open` 上电（等 STP 就绪→**先注册 STP 事件回调、再 func_on**；STP 未就绪返回 `-EAGAIN` 而不是"半上电"）、`read/write` 收/发 `GPS_TASK_INDX` 原始字节、`close` 下电；空闲/忙自适应轮询 20 ms/200 ms；无 `reg`、无中断。设备树节点 `gnss { compatible = "mediatek,mt6735-gnss"; }` **必须放根节点下**（不能放 `consys@18070000` 下面——厂商 consys 驱动不做 `of_platform_populate()`，放里面不会创建 platform device） |
| 外部 LNA | 由 WMT 栈驱动 **GPIO61**（DT `gps_lna_pins_{init,oh,ol}` 挂在 consys 节点）+ **VCN28** 供电（`co_clock_flag=1`）；`/etc/firmware/WMT_SOC.cfg` 里是 `wmt_gps_lna_enable=0`（走 host GPIO）/`co_clock_flag=1`。缺这些 NMEA 能出但永远 0 星（R87 修复后 TTFF 36 s、6 星、CN0 40.2） |
| 协议层 | 不在内核、也不在主线任何现成守护进程（gnss-share 不认 MTK 私有协议）。协议只在安卓闭源 **`libmnl.so`（ARM32, bionic, softfp ABI, 1.9 MB stripped）** 里：announce 握手 → DSP 代码下载（~1417 B）→ 配置 → 主机侧用回调生成 `$GNGGA/$GNRMC/$GPGSV/$GNZDA/…` |
| 用户态运行 | 在 arm64 的 Debian 上通过 **32 位 armhf 兼容栈**跑这个库：`/opt/armhf/` 带一套 armhf glibc 运行时 + 自带 `ld-linux-armhf.so.3`（不依赖宿主 libc，musl/glibc 都行）；`LD_PRELOAD` 三个桥：`libsoftfpmath.so`（softfp libm 替代，必须最先；否则库的 libm 调用全返回 0 → 标定块全 0 → 固件拒收）→ `libbionicthr.so`（bionic 4 字节 pthread 对象映射到 glibc 对象）→ `libbionicshim.so`（`__errno`/`__strlen_chk`） |
| 守护进程 | 自写的 **`mnld-lite`**（`mnl-re/mnld-lite.c`，逆向/重实现的最小 mnld），最终用 **`proxy` 模式**（`mnld-lite-proxy proxy 86400 0xfe`）：库只负责驱动 DSP；NMEA 经管道交给**静态、无 MTK 依赖**的 `v168-nmea-fanout`，发布到 **Unix socket** `/run/v168-gnss.sock`（GeoClue `[network-nmea]`）和 **pty** `/dev/ttyGNSS0`（gpsd）。`v168-gnssd-pipeline.sh` 做 SEED/SAVED/WORK 状态隔离与"只有真正发过 NMEA 才提升状态"的防毒化逻辑 |
| 定位解算 | 在 DSP 侧；主机侧只做协议 + 格式化。**室内无星**：NMEA 仍出（默认位置、GGA 质量位 0）；**室外真定位**：R87 用库 harness 实测 TTFF 36 s / 6 星；经 `v168-gnssd → gpsd/GeoClue` 的室外真定位闭环仍待现场复核（F5） |
| NVRAM | 首次需从本机 `nvram` 分区提取 GNSS 种子（`v168-nvram-extract.py` → `APCFG/APRDEB/GPS`、`CALIBRAT/EL6N_000`）；之后状态自持 |

## 2. 目录

```
rootfs/gnss/
├── README.md                 本文件
├── 90-v168-gnss.rules         udev：/dev/gnss0 → /dev/stpgps（给 MTK 自带 mnld 的兼容名）
└── mnl-re/                    自研/逆向工具源码（来自主工程 tools/mnl-re/，42 个文本文件）
    ├── mnld-lite.c            自写 mnld（协议核心；proxy/serve 补丁的基底）
    ├── patch-mnldlite-keepalive.py + mnld-lite-keepalive-{helper,exit}.c   REAL_FIX 判定/跑满 runtime
    ├── patch-mnldlite-proxy.py            加 proxy 模式（当前 pipeline 用；注意脚本里路径写死 /root/mnld-lite/mnld-lite.c）
    ├── patch-mnldlite-serve.py + mnld-lite-serve-{helpers,nmea}.c       旧单进程 serve 模式（含 $GNZDA 补发）
    ├── patch-mnldlite-fakefw.py           调试用假固件应答
    ├── v168-nmea-fanout.c + build-nmea-fanout.sh   静态 armhf 扇出（proxy → socket + pty）
    ├── softfp-math.c / softfp-mathcheck.c / math-bridge.h / hard-math.c + build-mathbridge.sh + patch-softfp-abi-flag.py   libsoftfpmath.so 桥
    ├── libbionicthr.c / bionic-shim.c     libbionicthr.so / libbionicshim.so 源码
    ├── build-runtime.sh                   组装 /opt/armhf 的 armhf glibc 运行时（从交叉工具链 sysroot 拷）
    ├── v168-nvram-extract.py              nvram 分区 → GNSS 初始种子
    ├── analyze-f5-log.py / fake-nmea-fix.py / dsp-*.py / gpstrace2.c / io-trace.c / bttrace.c / sweeps…（逆向与现场诊断）
```

> 不包含：`mnld.android.bin`（原厂 Android `mnld` 二进制，闭源，未分发）、`libmnl.so`（原厂闭源库，未分发）。

其余相关文件在 `../userspace/gnss/`：`v168-gnssd.service`、`v168-gnssd-pipeline.sh`（单元 ExecStart）、
`v168-gnssd-setup.sh`（一键接入 gpsd/GeoClue）、`v168-earlyopen-probe.*`（R91 现场探针）、
`v168-win-*`/`v168-r90-acceptance.sh`（验收脚本）。

## 3. `/opt/armhf/` 部署清单（出机 rootfs 里的实际布局）

| 文件 | 来源 |
| --- | --- |
| `ld-linux-armhf.so.3`、`libc.so.6`、`libm.so.6`、`libgcc_s.so.1`、`libstdc++.so.6.0.33`、`libc.so→libc.so.6`、`libm.so→libm.so.6`、`libstdc++.so(.6)→libstdc++.so.6.0.33` | 跑 `mnl-re/build-runtime.sh`（从 `/usr/arm-linux-gnueabihf/lib` 拷；也可用 Debian armhf 的 glibc 包） |
| `libmnl.so` | **闭源**：从自己的手机 Android `/system/lib/libmnl.so` 取出（md5 `1ee654c889fc69534f2d330a8f53aed8`）；不入库 |
| `libsoftfpmath.so` | `sh mnl-re/build-mathbridge.sh`（需 `arm-linux-gnueabihf-gcc`；脚本自动做 `patch-softfp-abi-flag.py` 翻转 EABI 标志） |
| `libbionicthr.so` | 用 `arm-linux-gnueabihf-gcc -O2 -fPIC -shared -o libbionicthr.so libbionicthr.c -ldl -lpthread` 编译 |
| `libbionicshim.so` | 用 `arm-linux-gnueabihf-gcc -O2 -fPIC -shared -o libbionicshim.so bionic-shim.c` 编译 |
| `mnld-lite-proxy` | `mnld-lite.c` 先跑 `patch-mnldlite-keepalive.py`，再跑 `patch-mnldlite-proxy.py`（脚本里路径写死，按需改），然后 `arm-linux-gnueabihf-gcc -O2 -march=armv7-a -mfpu=vfpv3-d16 -mfloat-abi=hard -o mnld-lite-proxy <patched>.c -ldl -lpthread -lm` |
| `v168-nmea-fanout` | `CC=arm-linux-gnueabihf-gcc sh mnl-re/build-nmea-fanout.sh`（静态） |
| `v168-gnssd-pipeline.sh`、`v168-gnssd.service`、`v168-gnssd-setup.sh`、`v168-earlyopen-probe.sh` | 从 `userspace/gnss/` 拷入（`v168-gnssd-setup.sh` 会从 `/opt/armhf/` 取 service） |

> `patch-mnldlite-proxy.py` 当前把目标写死为 `/root/mnld-lite/mnld-lite.c`；在别处构建时把该路径改成你的构建副本或先放到 `/root/mnld-lite/`。
> `build-mathbridge.sh` 默认 `OUT=.`，在 `mnl-re/` 下运行会在当前目录生成 .so，拷到 `/opt/armhf/`。
> 实测构建与排障记录见主工程 `notes/round85…round91` 与 `docs/27`、`docs/28`。

## 4. 安装 / 开机流程

```sh
# 1) /opt/armhf 按上表放好；固件（/etc/firmware/WMT_SOC.cfg 等）来自原厂备份
# 2) 内核模块自动加载：/etc/modules-load.d/v168-connectivity.conf 含 gnss-mtk-connsys
#    （v168-wmt-up.sh 的 MODULES 里也有）；需 depmod 后 /dev/gnss0 才会出现
install -m 0644 90-v168-gnss.rules /etc/udev/rules.d/90-v168-gnss.rules
udevadm control --reload; udevadm trigger --subsystem-match=gnss --action=add   # /dev/stpgps -> gnss0

# 3) 接线 gpsd + GeoClue（幂等；装 gpsd gpsd-clients geoclue-2.0 socat）
sh /opt/armhf/v168-gnssd-setup.sh
#    写 /etc/default/gpsd（DEVICES=/dev/ttyGNSS0）、gpsd drop-in（After=v168-gnssd）、
#    geoclue.conf 的 [network-nmea] nmea-socket=/run/v168-gnss.sock；
#    只 enable gpsd/geoclue，**不 enable v168-gnssd**（按需启动，避免开机 ~20 s 时和 WMT 初始化抢跑）

# 4) 首次种子：从本机 nvram 提取一次（见 mnl-re/v168-nvram-extract.py），放 /var/lib/v168-gnss-seed/
#    之后 SEED/SAVED(/var/lib/v168-gnss)/WORK(/run/v168-gnss-work) 由 pipeline 管理

# 5) 使用时再起接收机（像原厂 Android 一样按需）：
systemctl start v168-gnssd.service
```

`v168-gnssd.service` 的 `ExecStart=/opt/armhf/v168-gnssd-pipeline.sh /run/v168-gnss.sock /dev/ttyGNSS0`；
pipeline 内部：

```
LD_LIBRARY_PATH=/opt/armhf
LD_PRELOAD=/opt/armhf/libsoftfpmath.so:/opt/armhf/libbionicthr.so:/opt/armhf/libbionicshim.so
/opt/armhf/ld-linux-armhf.so.3 --library-path /opt/armhf \
    /opt/armhf/mnld-lite-proxy proxy 86400 0xfe \
  | /opt/armhf/v168-nmea-fanout /run/v168-gnss.sock /dev/ttyGNSS0
```

## 5. 验收

```sh
systemctl is-active v168-gnssd gpsd geoclue      # active
ls -l /run/v168-gnss.sock /dev/ttyGNSS0 /dev/stpgps
timeout 5 socat - UNIX-CONNECT:/run/v168-gnss.sock | head -5      # $GNGGA/$GPGSV/$GNZDA...
timeout 10 gpspipe -w | grep -m2 -E '"class":"DEVICE"|"class":"TPV"'  # gpsd 解析到 NMEA
# 室内：GGA 质量位 0（无 position TPV）；室外：质量位 >0、出现 position TPV
```

当前状态（诚实口径）：

- ✅ 内核驱动 / DTS / LNA / 配置齐备；`/dev/gnss0` 上电、DSP 下载、NMEA 输出、gpsd TPV（含 UTC 时间戳）、GeoClue 配置就绪均已实测。
- ⚠ **室外真定位经 daemon → gpsd/GeoClue 的现场闭环尚未复核**（主工程 `notes/待现场测试清单.md` F5；R87 用库 harness 已验证 TTFF 36 s / 6 星 / CN0 40.2，R89/R90 室内验证通过，室外失败过一次后定位到"种子/DSP 状态"问题并做了 SEED/SAVED/WORK 方案，待下一次窗口确认）。
- ⚠ 历史记录：R90 一次室外测试中 NMEA 有数据但 GGA quality 恒 0（DSP 降级态），根因是：驱动层 `open()` 顺序（先上电后注册 STP 回调丢应答）+ 开机 20 s daemon 抢跑 + 库的持久状态污染；前三项已分别修掉（R90 驱动顺序、单元按需启动+退避重启+8 次熔断、R91 SEED/SAVED/WORK）。详见主工程 `docs/28` §7–§11 与 `notes/round90-gnss-bringup-race.md`、`notes/round91-gnss-open-hardening.md`。
- ⚠ 与安卓的差异：`/dev/stpgps` 上的 mnld 专用 ioctl（7/8/9、GPS_IC version 等）驱动未实现（我们自己的 mnld-lite 不用它们）；`$GNRMC` 日期字段通过 `$GNZDA` 补发解决（gpsd 侧告警消失）。
