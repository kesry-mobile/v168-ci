# rocknix · V168 的 ROCKNIX（移植版）出包

把官方 ROCKNIX 的用户态装到 V168（MT6737T 手机）上：内核用 `kesry-mobile/kernel` 的 `v168-rocknix-7.0.10` 分支，
用户态取自官方发布包（默认 H700：与本机同为 4×A53），只替换与设备有关的部分。原理、分区布局、刷机步骤和
已知限制见 [`docs/13-rocknix.md`](../docs/13-rocknix.md)；工作流是 [`.github/workflows/rocknix.yml`](../.github/workflows/rocknix.yml)。

| 文件 | 作用 |
| --- | --- |
| `build-rootfs.sh` | 主脚本：解官方包 → 抽 initramfs → 改 SYSTEM（换模块、加固件 / wmtctl / 设备配置、改默认设置、停用危险功能）→ 重打 squashfs → 装 ext4 → 转 Android sparse → 自检 |
| `extract_initramfs.py` | 从官方 KERNEL（内嵌 gzip 的 initramfs）里抽出 `initramfs.cpio.gz`，给 boot.img 的 ramdisk 段用 |
| `check_kernel_config.py` | 内核编完后核对 `.config`：ROCKNIX 的 initramfs / 用户态要的选项必须内置，设备驱动必须存在，模块不能压缩 |
| `test-migupad.py` | 咪咕手柄中间层的纯 Python 单测（组帧/校验、键位与坐标映射、uinput 结构体、虚拟手柄按需创建/销毁、通道选择与超时收手），由 `build-rootfs.sh` 在打包前直接运行，不需要蓝牙或手柄硬件 |
| `overlay/` | 原样叠到 SYSTEM 根上的文件：V168 设备 quirk、WMT / WLAN / 扩容的 systemd 服务和脚本、USB OTG 角色管理（`v168-usb-mode.service` + `udev` 规则，默认 device、OTG 自动 host、手动 OTG 5V）、咪咕手柄中间层（`usr/lib/v168-migupad/` + `v168-migupad.service`）、Switch UI 输入与默认配置迁移脚本（`usr/config/autostart/v168-ui-prefs`，v5 一次性切 New-Switch2 / 网格列表 / 全屏菜单 / 底部帮助提示）、sway 触摸映射 |
| `prebuilt/emulationstation` + `build-rootfs.sh` 的 `PATCHED_ES_SHA256` | V168 定制 EmulationStation 预编译二进制（严格核对 sha256 后装进 `usr/bin`）。补丁源码在远端分支 `es-custom` 的 `es-custom/systemview.patch`（推该分支触发 `build-es-custom.yml` 在原生 ARM64 runner 编译，取回 `es-custom-bin` 产物更新这里） |
| `../themes/New-Switch2/` | Switch 定制主题与默认主题唯一维护位置（`build-rootfs.sh` 打包时用仓库这份覆盖 overlay 里的底本）。首页（Switch HOS 深/浅双配色软件排、单圈头像、横向充电电池、青色标题在选中封面上方居中、右下 `+ 选项`/`A 开始`）与游戏网格（5×2 封面卡片、右下 `+ 选项`/`B 返回`/`A 启动`）及菜单/弹窗/键盘均由定制 ES 原生 C++ 按 HOS 官方布局坐标绘制，主题提供背景/顶栏/圆角九宫格与图标素材、配色字体与音效；预编译 ES 对应 `es-custom` 分支 `systemview.patch`，详见 [`docs/13-rocknix.md`](../docs/13-rocknix.md) 第 11.16–11.17 节 |
| `stubs/disabled.sh` | 替换掉会在手机上闯祸的命令（`installtointernal`、`rocknix-update`、`updateabl`） |

这些脚本只在 CI 里跑（需要 root、`squashfs-tools`、`e2fsprogs`），本地不做构建。
