# initfs · V168 rescue initramfs

给 V168（MediaTek MT6737T，arm64 主线内核 + 支持 64 位引导的 LK）用的最小救援
initramfs：PID 1 直接是一个 shell 脚本，提供 busybox 全套 applet、`parted`、
USB 模拟串口控制台（CDC-ACM）、以及可靠的 `reboot` / `poweroff`。

构建**只下载官方二进制 + 打包**，不编译任何代码，所以本地也能跑；内核编译仍然
只在 CI 里做（见仓库 README 的「禁止在本地编译内核」）。

```
initfs/
├── build.sh     构建脚本：下载 apk → 校验 sha256 → 解包 → 组装 rootfs → 打 cpio.gz
├── init         PID 1 脚本（装进镜像的 /init）
├── mkcpio.py    确定性 cpio newc 打包器（纯标准库，不依赖系统 cpio）
├── elfcheck.py  打包前静态校验：ELF 架构 + PT_INTERP + DT_NEEDED 是否齐全
└── README.md    本文件
```

产物在 `out/`（已被 `.gitignore` 忽略）：

| 文件 | 说明 |
| --- | --- |
| `out/initramfs.cpio.gz` | 内核 initramfs（约 1.7 MiB），`kernel.yml` 会把它放进 boot.img 的 ramdisk 段 |
| `out/initfs-info.txt` | 组件版本/sha256、产物 sha256、镜像内条目清单 |

## 组件来源与校验

全部取自 **Alpine Linux v3.22 aarch64 官方仓库**，版本和 sha256 在 `build.sh` 里钉死；
版本对不上或下载失败会直接报错退出（不会静默产出半成品镜像）。

镜像地址前缀：`https://dl-cdn.alpinelinux.org/alpine/v3.22/main/aarch64/`

| 包 | 镜像内用途 | sha256 |
| --- | --- | --- |
| `busybox-static-1.37.0-r21.apk` | `/bin/busybox`（**静态**，含 sh/ls/mount/dmesg/reboot/ip/udhcpc/vi/mdev… 全套 applet） | `0abd6363fa000084690b08e3df5500c3ea890a641d6807666c06ad2b0fa60541` |
| `parted-3.6-r2.apk` | `/sbin/parted` + `/usr/lib/libparted.so.2.0.5` | `78ca87a06cdea79369b57def3e6a100d82ad5d250d651b153791f813754daafe` |
| `musl-1.2.5-r13.apk` | `/lib/ld-musl-aarch64.so.1`（parted 的动态加载器） | `d616c430bcbe0bf452b7f6ea2669f2cad14e85644a7599f4f495115d021742ef` |
| `libblkid-2.41.6-r1.apk` | `libblkid.so.1`（parted 读分区表用） | `76a8fbfae2ab5ff50c7f30e22812c403a2d9375de85a0a0f2c288ab906d24fb4` |
| `libuuid-2.41.6-r1.apk` | `libuuid.so.1` | `24e944e8270c0626a0c2083bcdd4f3ee636923ca1f86fc32caa22c5462ce26b9` |
| `libeconf-0.6.3-r0.apk` | `libeconf.so.0`（libblkid 依赖） | `cdd4311aff72d53056134468b68a68f22829f995627b434d2f88960884319de9` |
| `readline-8.2.13-r1.apk` | `libreadline.so.8`（parted 交互模式） | `334af29dbf6b5a71a87af4d6a58e2967a8f711a51d00093de0e1498daf83ceb2` |
| `libncursesw-6.5_p20250503-r0.apk` | `libncursesw.so.6`（readline 依赖） | `419b375e8a4345e7172b1f0f3a3c57db61374f5408cdb875d9e860bd4c243aca` |
| `device-mapper-libs-2.03.32-r0.apk` | `libdevmapper.so.1.02`（libparted 的 DT_NEEDED） | `62760ef303a954e7980bf17f794e82cc045993caf693025948a0101154271733` |
| `ncurses-terminfo-base-6.5_p20250503-r0.apk` | `/etc/terminfo`（vt100/xterm/linux…，终端类型数据库） | `3d37403e0b5ab9eb0c1ce269444e4a385faec9fe6af452c1c6956806b13d2bd6` |

说明：

- **busybox 是静态的**（166 万字节的 `busybox.static`，无 PT_INTERP），镜像里只有一个
  大二进制 + 一批符号链接；`init` 启动后还会尝试 `busybox --install -s` 补齐其余 applet。
- **parted 没有可用的静态构建**（Alpine 没有 `parted-static`，社区预编译的多为
  glibc/Android bionic 目标），所以走「musl 动态库」路线，把 DT_NEEDED 闭包一起塞进
  镜像；闭包用 `elfcheck.py` 静态校验（不执行 aarch64 代码），缺一个库就构建失败。
- `parted` 之所以还带 readline/ncurses：`parted` 二进制本身就链了它们；缺了会在加载阶段
  报 `Error loading shared library`，所以照依赖闭包收进来。terminfo 是为了让交互模式
  （`parted /dev/mmcblk0` 进提示符）正常显示。
- 镜像里不装内核模块（`kernel.yml` 只出 `Image.gz`，不出 modules）。需要 gadget/musb
  之类驱动时，请在 defconfig 里编成 `=y`。

## 本地构建

依赖：`bash`、`curl`、`tar`、`gzip`、`sha256sum`（或 `shasum`）、`python3`（只用标准库）。
**不需要交叉工具链，也不需要 root。**

```bash
# 在仓库根目录执行；产物到 out/
initfs/build.sh

# 指定输出目录 / 下载缓存 / 国内镜像（默认 dl-cdn.alpinelinux.org）
initfs/build.sh --out /tmp/initfs-out \
                --cache ~/.cache/v168-initfs \
                --mirror https://mirrors.tuna.tsinghua.edu.cn/alpine/v3.22/main/aarch64

# 留着组装目录看中间结果（排查 ELF 依赖时有用）
initfs/build.sh --keep-work
```

可复现性：`mkcpio.py` 固定 mtime/uid/gid 并按路径排序，`gzip -9 -n` 不写时间戳与文件名，
所以同样的输入两次构建字节一致（本地已用不同临时目录验证 sha256 相同）。
当前产物（本仓库组件版本下）：`out/initramfs.cpio.gz`，1,815,751 字节，sha256
`fa567dff9a9f48006981a3e8b1fd81f307f9997dfcdb1dd83f23cd3941aed698`，会被记进
`out/initfs-info.txt`（换组件版本/改 `init` 都会变，属正常）。

## init 做了什么

`init`（PID 1）按顺序：

1. 挂载 `/proc`、`/sys`、`/dev`（`devtmpfs`，失败回退 `tmpfs` + `mknod` + `mdev`）、
   `/dev/pts`、`/sys/kernel/config`、`/tmp`、`/run`、`/dev/shm`；把 `mdev` 设为热插拔助手；
2. 用 configfs 建 CDC-ACM gadget：`/sys/kernel/config/usb_gadget/g1`
   （`idVendor=0x1d6b`、`idProduct=0x0104`、`functions/acm.usb0`、绑第一个 UDC）。
   **失败只告警不退出**（可能没接 USB、没有 UDC、内核没编 gadget）；
3. 写 `/etc/profile`（banner + `PS1`）和 `/sbin/reboot`、`/sbin/poweroff`、`/sbin/halt`
   包装脚本（都走 `busybox reboot -f` 之类强制变体）；
4. 给 `ttyS0`（板载串口）和 `ttyGS0`（USB 模拟串口）各起一个 respawn 的交互 shell；
5. 把 SIGTERM 映射成「强制重启」——所以裸 `busybox reboot` 也能重启，不会卡在等 init；
6. 进入 `sleep 3600 & wait` 的 PID 1 回收循环（不会退化成忙等）。

内核相关前提（缺了只是对应功能失效，不会 panic）：

| 功能 | 需要的内核配置 |
| --- | --- |
| initramfs 启动 | `CONFIG_BLK_DEV_INITRD=y` + `CONFIG_RD_GZIP=y` |
| `/dev` 自动节点 | `CONFIG_DEVTMPFS=y`（建议 `CONFIG_DEVTMPFS_MOUNT` 不需要，init 自己挂） |
| USB 模拟串口 | `CONFIG_USB_CONFIGFS=y`、`CONFIG_USB_CONFIGFS_ACM=y`（或 `CONFIG_USB_G_SERIAL`）、对应 UDC 驱动（MT6735 是 musb） |
| `parted` 看到分区 | 对应 MMC/存储驱动 `=y` |

## USB 模拟串口怎么用

1. 设备启动后 init 建 gadget 并绑定 UDC（日志里会打印 `USB 模拟串口已绑定`）；
2. 用支持数据的 USB 线把设备接 PC；
3. PC 上出现 `/dev/ttyACM0`，`screen /dev/ttyACM0 115200`（或 `minicom -D /dev/ttyACM0`、
   `picocom -b 115200 /dev/ttyACM0`）就能进 shell；
4. 拔插 USB 后 shell 会由 respawn 循环重新拉起（最多等 60 s 没出现 `ttyGS0` 会告警）。

板载串口 `ttyS0` 同理（需要硬件引出 UART）。内核命令行如果需要串口日志，
在 `kernel.yml` 的 `cmdline_extra` 输入里加 `console=ttyS0,115200n8`（默认不加）。

## reboot / poweroff

```sh
reboot        # /sbin/reboot：sync 后 busybox reboot -f（PID 1 是 shell 也能真重启）
poweroff      # 强制关机
halt          # 同 poweroff
```

`/sbin/*` 在 PATH 里排在 `/bin` 之前，所以会盖过 busybox 的同名 symlink。

## 本机为什么能跑、又验证不到什么

- 能验证：下载与 sha256、apk 解包、ELF 架构/依赖闭包（`elfcheck.py`）、cpio 结构
  （`mkcpio.py --list`）、可复现性、`build.sh` 的失败分支（坏 sha256 / 连不上镜像）、
  以及把产物塞进 boot.img 之后头部字段（`tools/bootimg.py info` 回读断言）。
- 验证不到：init 只在真机/模拟器上有意义，本地没有 aarch64 运行环境（没装 qemu-user），
  所以 `init` 只做了 `sh -n` 语法检查 + 逐段代码审查；gadget/UDC 的具体名字、MT6735
  的 swiotlb 等细节要上机确认。
- 已知风险：`busybox --install -s` 依赖 Alpine 的 busybox 是否编了
  `FEATURE_INSTALLER`（没编则只剩 `build.sh` 预装的那批 symlink，够用）；
  `parted` 是动态二进制，若哪天 Alpine 升级 soname，必须同步更新本文件与 `build.sh`。
