# tools · 有效脚本

本目录只放**经过验证、可直接复用**的脚本。试验性、一次性脚本放工作区的 `temp/`，验证通过后再搬进来。

## 约定

- 命名：`<对象>-<动作>.sh`，如 `boot-unpack.sh`、`boot-pack.sh`、`lk-info.sh`、`bootopt-get.sh`。
- 每个脚本：`#!/usr/bin/env bash` + `set -euo pipefail`、`--help` 说明用法、参数里传输入输出路径。
- 不硬编码工作区绝对路径；不打印、不写入 token 等凭据；不擅自写分区设备。
- 脚本头部注释写明：用途、依赖（`mkbootimg` / `unpackbootimg` / `dtc` 等）、用法示例、最后验证日期。
- 破坏性操作（写 `lk`/`tee`/`preloader` 等分区）默认拒绝执行，必须显式 `--i-know-what-im-doing`。

## 计划中的工具

| 脚本 | 用途 | 状态 |
| --- | --- | --- |
| `boot-unpack.sh` | 解包 Android boot image（header + kernel + ramdisk + dtb/cmdline），输出到指定目录 | 待写（P1 打包首版内核时落地） |
| `boot-pack.sh` | 按 V168 参数打包 boot image（支持 32/64 位布局切换） | 待写 |
| `bootopt-get.sh` | 读取/校验 boot image cmdline 中的 `bootopt` 三段与 kernel_addr 对齐 | 待写 |
| `lk-info.sh` | 解析 `lk.img` 头部与关键字符串，判定平台与是否含 K64 分支 | 待写 |
| `partition-check.sh` | 校验 `android/` 备份的完整性与分区大小 | 待写 |

## 关联文档

- 引导链与 64 位打包参数：`docs/1-lk-boot-64bit.md`
- 进度与文档索引：`docs/0-progress.md`
