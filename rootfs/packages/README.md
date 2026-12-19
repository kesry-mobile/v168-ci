# rootfs/packages —— 出机根文件系统的软件包清单与包集

V168 的根文件系统是 **Debian 13 (trixie) arm64**，由主工程的 `tools/mkdebian.sh`
（`debootstrap --foreign --variant=minbase` + systemd 等）起步，之后逐轮装包、覆盖配置，
最后打包成 ext4 镜像，由 initramfs 从 eMMC 的 userdata 分区 loop 挂载为 `/`。

本目录记录"最终跑起来的那份 rootfs 里装了什么"，方便复现或审计。

## 文件

| 文件 | 内容 |
| --- | --- |
| `dpkg-packages.tsv` | 从设备上 `dpkg-query -W -f '${Package}\t${Version}\t${Status}'` 抓取的全部 **622** 个已登记包（name / version / status 三列） |
| `apt-manual-install.txt` | 通过 `apt-get install` 手工追加的包（来自 `/var/log/apt/history.log`；基础包由 debootstrap 安装） |
| `bundles/nmdeb.tgz` | **NetworkManager 1.52.1-1** + `libnm0` + dbus/udev/polkit 等依赖，共 68 个 arm64 `.deb`（17 MB） |
| `bundles/bluedeb.tgz` | **BlueZ 5.82-1.1** + 运行时依赖，共 21 个 arm64 `.deb`（6 MB） |
| `bundles/wpasupplicant_arm64.deb` | wpa_supplicant 2:2.10-24 arm64 单包（1.3 MB） |

> `dpkg-packages.tsv` **不包含** NetworkManager / BlueZ 两套包：它们是用 `dpkg-deb -x`
> 直接解到 `/` 的（不经 dpkg 登记，见 `userspace/networkmanager/nm-install.sh`），
> 所以 `dpkg-query` 看不到；实际文件在 rootfs 里，`systemctl` 能看到
> `NetworkManager.service`、`bluetooth.service`。`libbluetooth3 5.82-1.1` 在清单里，
> 是 BlueZ 的库被单独登记的部分。

## 两套 bundle 怎么装的

### NetworkManager（`userspace/networkmanager/nm-install.sh`）

- 把 `nmdeb.tgz` 解到 `/root/nmdeb`，运行 `sh /root/nm-stage/nm-install.sh`（脚本在
  `userspace/networkmanager/`）。
- 脚本先备份一切会被覆盖的路径到 `/root/nm-backup` 并把清单写到
  `/root/nm-manifest.txt`，再逐包 `dpkg-deb -x`，然后 `systemd-sysusers`、建
  `/run/NetworkManager` 等运行时目录、处理 `regulatory.db`、装 `NetworkManager.conf`
  与示例连接档案（`example-ssid*.nmconnection`，**已抹掉真实 SSID/PSK**）。
- 回滚：`sh userspace/networkmanager/nm-revert.sh`。
- 关键点（踩过的坑，详见主工程 `docs/02` D-1/D-2）：`wpasupplicant` 不能只拷二进制
  （有 D-Bus 激活文件）；NetworkManager 依赖 udev 在跑，而 minbase 里原本**没有 udev**。

### BlueZ

- `tar xzf bundles/bluedeb.tgz -C /root/bluedeb`，然后对所有 `.deb` 做
  `dpkg-deb -x <deb> /`（同 `nm-install.sh` 的提取方式；蓝包列表可作备份清单）。
- 启动链：`v168-bt.service`（`userspace/systemd/v168-bt.service`）→ `v168-bt-up.sh`
  （`userspace/scripts/v168-bt-up.sh`）：modprobe 蓝牙/STP 模块 → 等 `hci0` →
  `hciconfig hci0 up`；`bluetooth.service`（发行版原生，`AutoEnable=false`）。
- 调试工具 `btup`（`userspace/bt/btup.c`，20 行，直接 `ioctl(HCIDEVUP)` 拉 hci0）——
  用来在不起 BlueZ 的情况下单独验证 HCI 通路。

### wpa_supplicant

- `bundles/wpasupplicant_arm64.deb` 可用 `dpkg -i` 安装（在 `dpkg-packages.tsv` 里
  能看到 `wpasupplicant 2:2.10-24`）。
- 本机最终由 NetworkManager 管理连接；wpa_supplicant 只作为依赖/回退。

## 没放进来的东西

| 项 | 为什么 / 怎么获得 |
| --- | --- |
| `v168-rootfs.img`（约 1.3 GB ext4） | 根文件系统镜像本身太大且含个人数据/密钥，不入库；按本文与 `rootfs/README.md` 重建，或从主工程备份 |
| WMT/WiFi/BT/GNSS 固件（`/etc/firmware`、`/lib/firmware` 里拷贝的 `WMT_SOC.cfg`、`ROMv2_lm_patch_*`、`nvram/WIFI*` 等） | 原厂 Android 分区里的闭源二进制，**不随本仓库分发**；从自己的原厂备份 `/system/etc/firmware/` 拷入（主工程 `docs/` 有清单） |
| `artifacts/rootfs-tools`（v4l2-compliance / v4l2-ctl 验证包） | 可选验证工具，未纳入本分支 |
| 摄像相关组件（`v168-preview`、camera-flash、imx219/seninf 模块） | 摄像仍在推进、未完成，按要求**暂不提交** |
