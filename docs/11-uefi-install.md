# 在 V168 上安装 UEFI 并引导 Debian 13

本文面向第一次拿到这台设备的人：从零开始，把 UEFI 刷进 boot 分区，并让它从 eMMC 上的 ESP 引导 Debian 13。
全部操作只需要一台电脑、一根 USB 线和设备的 fastboot 模式，不需要拆机。

> 状态（2026-12-23）：UEFI 镜像和 ESP 镜像都已由 CI 产出，但**还没有在真机上验证过**。
> 在验证通过之前，请只按「先试不刷」的方式使用；发现问题请把现象和 `/sys/fs/pstore/console-ramoops-0` 的内容反馈到 [v168-ci](https://github.com/kesry-mobile/v168-ci/issues)。

## 1. 准备

| 需要 | 说明 |
| --- | --- |
| 电脑 | Linux 或 Windows，装好 `fastboot`（Android platform-tools） |
| 设备 | V168，已经按主线 Linux 的流程分好区：`boot`、`esp`（partlabel `esp`，512 MiB）、`linux`（Debian 13 根分区） |
| 镜像 | 从 [v168-ci 的 Actions](https://github.com/kesry-mobile/v168-ci/actions) 下载 `edk2` 工作流最新一次成功运行的 `v168-uefi-release` 产物，解压得到安装包。里面有两个镜像、本文档和校验和 |

如果还没有给设备分区和装 Debian 13，先按 v168-ci 的 `docs/0-progress.md` 第 55 条起的流程做完，再回到这里。

安装包里的文件：

| 文件 | 用途 |
| --- | --- |
| `boot-uefi-v168.img` | UEFI 固件 |
| `esp-v168.img` | ESP 分区镜像（GRUB + 设备树 + 内核） |
| `INSTALL.md` | 本文 |
| `DESIGN.md` | 设计、驱动清单、已知限制 |
| `SHA256SUMS` | 两个镜像的校验和，刷之前先 `sha256sum -c SHA256SUMS` |

## 2. 先试不刷：在内存里启动 UEFI

这一步不改写任何分区。镜像有问题时长按电源键重启即可回到原来的系统。

```bash
# 1) 让设备进入 fastboot（关机后按住音量下再插 USB，或在系统里执行 reboot bootloader）
fastboot devices                       # 应能看到一台设备

# 2) 在内存里启动 UEFI
fastboot boot boot-uefi-v168.img
```

正常的话几秒内屏幕会出现 UEFI 的启动管理器界面（或直接进入 GRUB 菜单，如果 ESP 已经装好）。
按音量上 / 下移动、电源键确认。

### 2.1 结果怎么判读

没有出现 UEFI 界面时，先看**它会不会自己重启**，再决定下一步。这个判断方法在本机上验证过（见 v168-ci `docs/0-progress.md` 第 23–25 条）：LK 跳转后如果没人关掉看门狗，设备会在约 20 秒后自动重启；UEFI 一开始运行就会把它关掉。

| 现象 | 含义 | 下一步 |
| --- | --- | --- |
| 出现 UEFI 界面 | 入口和显示都通了 | 继续第 3 步 |
| 停在开机标志，**约 20 秒后自己重启**，如此反复 | UEFI 还没开始运行：入口程序没有被调用，或者 ATF 没有把控制权交给固件 | 长按电源键回到原系统；这种情况没有日志可读，把现象告诉我 |
| 停在开机标志或黑屏，**不重启** | UEFI 已经开始运行（看门狗已被关掉），但显示没有出来，或者卡在后面的某一步 | 长按电源键回到原系统，读下面的日志发给我 |

读日志（回到原系统后）。**注意：这条通道在本机上还没有成功取到过日志（2026-12-26 实测 `/sys/fs/pstore` 为空），暂时不能依赖；请以屏幕照片为准。**

```bash
cat /sys/fs/pstore/console-ramoops-0    # 或 /var/lib/systemd/pstore/ 下最新的 console-ramoops-0
```

这是 UEFI 运行时写进保留内存的日志，重启后可以读出来。把它和上面的现象一起反馈。

## 3. 装 ESP（引导程序 + 内核 + 设备树）

ESP 是 UEFI 启动 Linux 的地方：GRUB、主线内核的 `Image` 和设备树都在里面。

```bash
fastboot flash esp esp-v168.img
```

`esp-v168.img` 是一个完整的 FAT32 分区镜像（64 MiB），刷进 `esp` 分区即可。

## 4. 刷入 UEFI

确认第 2 步能进 UEFI 之后，再把它刷进 boot 分区：

```bash
fastboot flash boot boot-uefi-v168.img
fastboot reboot
```

此后开机会先进 UEFI，UEFI 的默认启动项（3 秒后自动进入）会从 ESP 上的 GRUB 引导 Debian 13。

## 5. 回到原来的直启 Linux

UEFI 出问题时不用拆机。让设备进入 fastboot，刷回直启 Linux 的 boot 镜像：

```bash
fastboot flash boot boot-linux-v168.img
```

`boot-linux-v168.img` 来自 v168-ci 的 `v168-build` 产物。也可以只在内存里试：

```bash
fastboot boot boot-linux-v168.img
```

## 6. 常用操作

| 想做什么 | 怎么做 |
| --- | --- |
| 临时改内核参数 | 把 `esp` 分区挂到电脑上（它是一块 FAT32），编辑 `EFI/BOOT/grub.cfg`。注意：GRUB 是 standalone 的，启动时用的是嵌入在 `BOOTAA64.EFI` 里的配置；改外面的文件后要重新运行 `edk2/tools/mkesp.sh` 生成镜像并重刷 |
| 在 UEFI 里用 U 盘 / 键盘 | 插上即可，UEFI 有 USB 主机驱动（未经真机验证） |
| 换内核 | 把新的 `Image` 放进 ESP 的 `/boot/vmlinuz`（同名覆盖），不用改 UEFI |
| 关掉 UEFI 直接进 Linux | 见第 5 节 |

## 6.1 从 TF 卡引导

GRUB 先找卷标为 `ESP` 的分区，找不到就在所有分区上找 `/boot/vmlinuz`。所以把同一个 `esp-v168.img` 写到 TF 卡（整卡写入，卡的卷标就是 ESP），拔掉 eMMC 上的 ESP 之后它也能引导：

```bash
# 卡在电脑上是 /dev/sdX；整卡写入会抹掉卡上所有内容，先确认设备名
dd if=esp-v168.img of=/dev/sdX bs=4M status=progress
```

这样可以在不动 eMMC 的情况下试新的内核或新的启动参数：改卡上 `/boot/vmlinuz` 或重新生成镜像写卡即可。根分区仍然是 eMMC 上 partlabel 为 `linux` 的分区。

## 7. 已知限制

- 所有驱动都只通过了编译，没有在真机上验证过：显示、按键、eMMC / TF 卡、USB 主机、实时时钟。
- 实时时钟的时间来自 MT6328，UEFI 里显示的时间是 UTC（没有时区设置）。
- 在 UEFI 里改的设置（启动顺序、超时）在**重启**后保留，但**断电或冷启动**后回到默认值。它们存在一块重启后保留的内存里，还没有写到 eMMC。
- 电量百分比是按电池电压粗略估算的（没有电量计），只够判断「是不是快没电了」。
- 没有 Secure Boot。
