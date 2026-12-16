# 0 · 移植进度总览

> `docs/` 的入口文档：记录当前进度，并指向各专题文档。每次有实质进展都更新本文件（编号只增不改名）。

## 当前状态

| 项 | 内容 |
| --- | --- |
| 阶段 | P0 完成 → P1（内核 bring-up）准备 |
| 刚完成 | ① boot.img 拆包分析 ② LK 结论修正（实机 64 位不可用，疑为对齐 trap 假阴性）③ kernel 7.3.9 源码基线 ④ 内核 dts + `v168_defconfig`（arm64）⑤ 两个 CI 工作流：kernel + lk_64 |
| 下一步 | ① 修 LK 工作流并出 `lk_64.bin` ② 实机刷 `lk_64.bin` + `boot.img` 验证 64 位链路 ③ 外设驱动（显示/触控/存储） |
| 阻塞项 | 等首次 CI 产物；`fastboot flash lk` 未实测（高风险，需回滚预案）；secure boot 对未签名 LK 的校验未知 |

## 进度记录

| 编号 | 日期 | 条目 | 状态 | 结论 / 文档 |
| --- | --- | --- | --- | --- |
| 1 | 2026-12-16 | 探查 LK 是否可以引导 64 位内核 | **已实机验证：不能** | 本机 LK 属社区 “broken bootloader”，不响应 `bootopt` 第三段；直改 bootopt 路线放弃，转社区 bootshim。另：`fastboot boot` 不可用、原 Android 系统已崩坏。详见 [1-lk-boot-64bit.md](1-lk-boot-64bit.md) |
| 2 | 2026-12-16 | 拆包 `android/boot.img`：Android 头、dtb 提取与反编译、内核压缩方式、ramdisk | 已完成 | boot image v0 / 页 2048 / 内核 32 位 zImage(gzip) 3.18.19 / 追加 dtb 69560 字节（model `MT6735`）/ ramdisk 含 fstab。产物在 `artifacts/boot/`，详见 [2-bootimg-analysis.md](2-bootimg-analysis.md) |
| 3 | 2026-12-16 | kernel 仓库初始化：`v168-7.3.9` 分支（上游 Linux 7.3.9 源码首次上传） | 已完成 | 分支 `b2f9b55`，96,107 个文件；整树单次推送 pack 约 296 MB，经 gh-proxy 被 `413`，改按 ~250 MB 原始字节拆 7 个提交分批推送，最终树与上游一致（工具：`tools/split-push.py`） |
| 4 | 2026-12-16 | 内核 CI 工作流 + rescue initfs：`.github/workflows/kernel.yml`、`initfs/` | **已完成，首次 Actions 运行成功**（run 49727866659） | ① CI：gh-proxy 克隆 `v168-7.3.9`、ccache（key 含分支 + commit + defconfig 哈希）、`make Image.gz dtbs`、构建 initramfs、`boot.img`（kernel 段 = `Image.gz`+dtb，`kernel_addr 0x40080000`、bootopt `64S3,32N2,64N2`）、artifact `v168-kernel`；② initfs：Alpine 静态 busybox + parted（musl 动态库闭包，sha256 钉死）、configfs CDC-ACM USB 串口、reboot/poweroff 包装，可复现 `initramfs.cpio.gz`（1.8 MB）。首次实跑产物：`Image.gz` 13,651,929 B、`v168.dtb` 9,800 B、`initramfs.cpio.gz` 1,815,751 B、`boot.img` 15,480,832 B（< 16 MiB），artifact `v168-kernel`；已解包复核 boot.img 头（`0x40080000` / `64N2` / dtb 追加）与 initfs 内容。详见 [../initfs/README.md](../initfs/README.md) |

| 5 | 2026-12-16 | kernel `v168-7.3.9` 新增 V168 主线设备树与 defconfig | **已完成，CI 编译通过** | `arch/arm64/boot/dts/mediatek/mt6735.dtsi`（529 行，社区基底 + 本树已有驱动）与 `v168.dts`（177 行，内存/reserved-memory/UART/MMC/USB）、`arch/arm64/configs/v168_defconfig`（2556 个 =y，源自 config-6.18.58）；kernel commit `5ccb99f`。CI 产出 dtb 9,800 B（反编译核对 model=`V168`/`mediatek,mt6735`/4×A53/psci）。详见 [3-64bit-chain.md](3-64bit-chain.md) |
| 6 | 2026-12-16 | LK 64 位出包工作流 `.github/workflows/lk.yml` + 补丁集 | 首次运行失败（DrvGen 编码/old_dct 缺失）→ 修复中 | 基于 SoCXin/MT6737 LK（pin commit）打 3 个补丁（bootopt 解析、K64 对齐重定位、V168_FORCE_K64 开关），产出 `lk_64.bin`；见 `lk/README.md` |

> 状态口径：**证据级** = 本机镜像 + 同平台源码 + 同类设备实证齐全，但尚未在本机实机跑通；**已验证** = 本机实测结论。

## 文档索引

| 编号 | 文档 | 内容 |
| --- | --- | --- |
| 0 | 本文件 | 进度与索引 |
| 1 | [1-lk-boot-64bit.md](1-lk-boot-64bit.md) | LK / ATF 引导 64 位内核的机制与证据、实机结论（不能）、bootshim 路线与刷写通路风险 |
| 2 | [2-bootimg-analysis.md](2-bootimg-analysis.md) | 原机 boot.img 结构分析、内核与设备树提取、ramdisk/分区表、对移植的影响 |
| 3 | [3-64bit-chain.md](3-64bit-chain.md) | 64 位启动链路：产物来源、LK 补丁、刷写/回滚、串口验证点、风险与 bootshim 备选 |

预留方向（按需新建，命名 `N-主题.md`）：3 号 内核 7.3.9 初始化记录、4 号 bootshim 方案与内存布局、5 号 设备树适配。

## 维护规则

- 编号连续；文档标题、编号定下后不改名，过期结论在原文标注“已失效”并保留。
- 每条进度写清：时间、结论、证据来源（本机镜像 / 源码 / 社区链接 / 实测）。
- 证据优先级：**本机镜像与实测 > 同平台设备与官方源码 > 论坛经验**；只有论坛说法时，状态记为“待验证”。
