# wmt/ — V168 WMT/WiFi/BT/GPS 用户态（Go 版 wmtctl）

原厂用户态 `wmt_loader`、`6620_launcher` 是 **Android bionic** 程序（NEEDED
`libc.so`/`libc++.so`/`libcutils.so`，PT_INTERP `/system/bin/linker`），在
musl initramfs 里不能执行。这里按 `artifacts/wmt/REPORT.md` 的逆向结果，用 Go
重新实现它们调用的**内核接口**，编译成 arm64 静态二进制，放进 initramfs 的
`/sbin/wmtctl`。

## 用法

```sh
wmtctl loader                 # wmt_loader 等价：/dev/wmtdetect 设 chipid + 初始化驱动
wmtctl launcher [-p DIR]      # 6620_launcher 等价：/dev/stpwmt 命令服务 + patch 元数据
wmtctl wifi on|off            # /dev/wmtWifi 写 '1'/'0'（WLAN 电源）
wmtctl all [-p DIR]           # loader + launcher（initramfs 的 /init 用这个）
wmtctl version
```

`initfs/init` 在 `/dev/wmtdetect` 存在时会自动执行 `wmtctl all`（后台），日志在
`/tmp/wmt.log`。

## 实现要点（对应内核源码/逆向报告）

| 步骤 | 内核接口 | 说明 |
| --- | --- | --- |
| 设 chipid | `/dev/wmtdetect` `GET_SOC_CHIP_ID`(0x80047703) → `SET_CHIP_ID`(0x40047701) | MT6735 原始 chipid 0x0321 归一化成 0x6735 |
| 初始化驱动 | `MODULE_CLEANUP`(0x80047705) → `DO_MODULE_INIT`(0x80047704) | 内核 `MTK_WCN_REMOVE_KERNEL_MODULE` 已定义，会走 `do_connectivity_driver_init()`：置 chip_type=SOC 并初始化 WMT/BT/GPS/WLAN |
| STP 配置 | `/dev/stpwmt` `SET_PATCH_NAME`(0x4008a004) → `SET_STP_MODE`(0x4004a005, 值 0x23) | SOC 流程 = BTIF(3) + FM_COMM(2<<4) |
| patch 元数据 | `SET_PATCH_NUM`(0x4004a00e) + `SET_PATCH_INFO`(0x4008a00f, `WMT_PATCH_INFO`) | 扫描 `-p` 目录（默认 `/vendor/firmware`）里 `ROMv2_lm_patch*`：offset 0x18 的 byte0 高/低半字节 = 总数/序号，后 3 字节进 `addRess`；**固件字节由内核自己 `filp_open` 读取并通过 STP 下发** |
| 命令服务 | `read()`/`write()` on `/dev/stpwmt` | 内核发 `open_stp`/`close_stp`/`rst_stp`/`srh_patch`/`baud_*`；用户态回 `ok`（内核只认前缀 ok） |
| WLAN 电源 | `/dev/wmtWifi` 写 `'1'`/`'0'` | 驱动内部 `mtk_wcn_wmt_func_on/off(WMTDRV_TYPE_WIFI)` |

注意：ioctl 号里的 size 字段按 **64 位内核**算（`char*`=8），所以 `SET_PATCH_NAME`
是 `0x4008a004`，不是原厂 32 位用户态用的 `0x4004a004`。

## 构建

CI（`.github/workflows/kernel.yml`）用 `actions/setup-go` + 下面命令构建，产物通过
`WMTCTL_BIN` 传给 `initfs/build.sh` 打进 initramfs：

```sh
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o wmtctl .
```

本地不编译（项目硬规则：构建都在 CI/远端）。

## 还没做的

- `wmtctl wifi on` 之后拉起 `wpa_supplicant`（musl 下还没有；P3 用户空间阶段）。
- BT/GPS：`/dev/stpbt`、`/dev/stpgps` 由对应用户态（BlueZ `bluetoothd`、`mnld`）打开，
  本工具只负责 WMT/STP 起来。
- `0x8004a01c`（nr=28，原机内核特有）：原厂 launcher 用它决定是否提前给 connsys 上电；
  语义未确认，本工具默认不调（可后续加 `-power-on` 选项）。
