# 0 · 移植进度总览

> `docs/` 的入口文档：记录当前进度，并指向各专题文档。每次有实质进展都更新本文件（编号只增不改名）。

## 当前状态

| 项 | 内容 |
| --- | --- |
| 阶段 | P0 完成 → P1（内核 bring-up）准备 |
| 刚完成 | ① boot.img 拆包分析（header / dtb / dts / 压缩方式 / ramdisk）② LK 引导能力结论修正为「不能引导 64 位（实机已验证）」③ kernel 仓库初始化：`v168-7.3.9` 上游源码基线已推送 |
| 下一步 | ① 定 32/64 位路线 ② 按社区 bootshim 方案处理 LK ③ 解决刷写/回滚通路 |
| 阻塞项 | 刷写主干道已通（`fastboot flash boot` 可用）；剩 `fastboot flash lk` 待实机确认 + LK_64/内核 CI 产物落地 |

## 进度记录

| 编号 | 日期 | 条目 | 状态 | 结论 / 文档 |
| --- | --- | --- | --- | --- |
| 1 | 2026-12-16 | 探查 LK 是否可以引导 64 位内核 | **已实机验证：不能** | 本机 LK 属社区 “broken bootloader”，不响应 `bootopt` 第三段；直改 bootopt 路线放弃，转社区 bootshim。另：`fastboot boot` 不可用、原 Android 系统已崩坏。详见 [1-lk-boot-64bit.md](1-lk-boot-64bit.md) |
| 2 | 2026-12-16 | 拆包 `android/boot.img`：Android 头、dtb 提取与反编译、内核压缩方式、ramdisk | 已完成 | boot image v0 / 页 2048 / 内核 32 位 zImage(gzip) 3.18.19 / 追加 dtb 69560 字节（model `MT6735`）/ ramdisk 含 fstab。产物在 `artifacts/boot/`，详见 [2-bootimg-analysis.md](2-bootimg-analysis.md) |
| 3 | 2026-12-16 | kernel 仓库初始化：`v168-7.3.9` 分支（上游 Linux 7.3.9 源码首次上传） | 已完成 | 分支 `b2f9b55`，96,107 个文件；整树单次推送 pack 约 296 MB，经 gh-proxy 被 `413`，改按 ~250 MB 原始字节拆 7 个提交分批推送，最终树与上游一致（工具：`tools/split-push.py`） |
| 4 | 2026-12-16 | 内核 CI 工作流 + rescue initfs：`.github/workflows/kernel.yml`、`initfs/` | 已完成（工作流尚未在 Actions 实跑） | ① CI：gh-proxy 克隆 `v168-7.3.9`、ccache（key 含分支 + commit + defconfig 哈希）、`make Image.gz dtbs`、构建 initramfs、`boot.img`（kernel 段 = `Image.gz`+dtb，`kernel_addr 0x40080000`、bootopt `64S3,32N2,64N2`）、artifact `v168-kernel`；② initfs：Alpine 静态 busybox + parted（musl 动态库闭包，sha256 钉死）、configfs CDC-ACM USB 串口、reboot/poweroff 包装，可复现 `initramfs.cpio.gz`（1.8 MB）。详见 [../initfs/README.md](../initfs/README.md) |

> 状态口径：**证据级** = 本机镜像 + 同平台源码 + 同类设备实证齐全，但尚未在本机实机跑通；**已验证** = 本机实测结论。

## 文档索引

| 编号 | 文档 | 内容 |
| --- | --- | --- |
| 0 | 本文件 | 进度与索引 |
| 1 | [1-lk-boot-64bit.md](1-lk-boot-64bit.md) | LK / ATF 引导 64 位内核的机制与证据、实机结论（不能）、bootshim 路线与刷写通路风险 |
| 2 | [2-bootimg-analysis.md](2-bootimg-analysis.md) | 原机 boot.img 结构分析、内核与设备树提取、ramdisk/分区表、对移植的影响 |

预留方向（按需新建，命名 `N-主题.md`）：3 号 内核 7.3.9 初始化记录、4 号 bootshim 方案与内存布局、5 号 设备树适配。

## 维护规则

- 编号连续；文档标题、编号定下后不改名，过期结论在原文标注“已失效”并保留。
- 每条进度写清：时间、结论、证据来源（本机镜像 / 源码 / 社区链接 / 实测）。
- 证据优先级：**本机镜像与实测 > 同平台设备与官方源码 > 论坛经验**；只有论坛说法时，状态记为“待验证”。
