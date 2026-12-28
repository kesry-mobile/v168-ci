# tools · 有效脚本

本目录只放**经过验证、可直接复用**的脚本。试验性、一次性脚本放工作区的 `temp/`，验证通过后再搬进来。

## 约定

- 命名：`<对象>-<动作>.sh` / `<对象><动作>.py`，如 `bootimg.py`、`dtb2dts.py`、`lk-info.sh`。Python 脚本用 argparse + 标准库，同样要有 `--help`。
- 每个脚本：`#!/usr/bin/env bash` + `set -euo pipefail`、`--help` 说明用法、参数里传输入输出路径。
- 不硬编码工作区绝对路径；不打印、不写入 token 等凭据；不擅自写分区设备。
- 脚本头部注释写明：用途、依赖（`mkbootimg` / `unpackbootimg` / `dtc` 等）、用法示例、最后验证日期。
- 破坏性操作（写 `lk`/`tee`/`preloader` 等分区）默认拒绝执行，必须显式 `--i-know-what-im-doing`。

## 计划中的工具

| 脚本 | 用途 | 状态 |
| --- | --- | --- |
| `bootimg.py` | boot.img `info` / `unpack` / `pack`（v0/v1/v2 头、page 对齐、bootopt 解析、追加 dtb 提取、压缩识别、`--decompress` 解压内核） | ✅ 已完成，回环打包与原镜像字节一致 |
| `dtb2dts.py` | dtb → dts 反编译（纯 Python，无 dtc 依赖） | ✅ 已完成，已用于 `artifacts/boot/dtb/dtb0.dts` |
| `bootopt-get.sh` | 读取/校验 boot image cmdline 中的 `bootopt` 三段与 kernel_addr 对齐 | 待写（对齐检查已在 `bootimg.py unpack` 的 `bootopt_detail` 中） |
| `lk-info.sh` | 解析 `lk.img` 头部与关键字符串，判定平台与是否含 K64 分支 | 待写 |
| `partition-check.sh` | 校验 `android/` 备份的完整性与分区大小 | 待写 |
| `split-push.py` | 大提交（如整棵内核源码）拆分成分批提交并逐批推送，绕开代理对大 pack 的 413 | ✅ 已完成，`v168-7.3.9` 即由它分批推送 |
| `release-assets.sh` | 发版资产整理：把三条线的 CI 产物改成 `boot-<系统>-<内核版本号>.img` / `rootfs-<系统>-<内核版本号>.{simg,img}`，生成 raw img、按 GitHub Release 2 GiB 上限分卷、汇总 `SHA256SUMS` / `release-info.txt` / `release-notes.md` | ✅ 已完成（只在 `release.yml` 里调用；本地可用假产物试跑，见 [docs/14-release.md](../docs/14-release.md)） |

## 用法示例

```bash
# 查看 boot.img 头与 bootopt
python3 tools/bootimg.py info android/boot.img

# 解包（--decompress 会额外解压内核并提取版本字符串）
python3 tools/bootimg.py unpack android/boot.img out/boot --decompress

# 重新打包（可改 kernel_addr / bootopt；64 位直改 bootopt 已被实机排除，此参数仅为演示能力）
python3 tools/bootimg.py pack out/boot out/boot.repack.img \
        --kernel-addr 0x40080000 --bootopt 64S3,32N2,64N2

# dtb 反编译
python3 tools/dtb2dts.py out/boot/dtb/dtb0.dtb -o out/boot/dtb/dtb0.dts

# 发版资产整理（prepare / finalize / notes，细节见 docs/14-release.md）
tools/release-assets.sh --help
```

## 关联文档

- 引导链与 64 位打包参数：`docs/1-lk-boot-64bit.md`
- 解包产物说明：`docs/2-bootimg-analysis.md`、`artifacts/boot/README.md`
- 进度与文档索引：`docs/0-progress.md`
