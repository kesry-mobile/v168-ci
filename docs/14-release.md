# 14 · 发版（release 工作流与资产命名）

> 2026-12-28 新增。正式发版统一由 `.github/workflows/release.yml` 完成：把三条线最近一次成功的
> CI 构建产物改成统一的 Release 文件名，生成 `rootfs-*.img`，打上 `YYYYMMDD-N` 版本号并发布到
> GitHub Release。EDK2 暂不入发版。

## 1. 结论

- **版本号**：`YYYYMMDD-N`，北京时间当天第 N 次发版，例如 `20261228-1`、`20261228-2`。
  GitHub tag、Release 标题和 Release 名都用这个版本号（不带 `v` 前缀）。
- **触发**：推 tag（如 `git tag 20261228-1 && git push origin 20261228-1`）自动触发；
  也可以在 Actions 里手动 `Run workflow`（`workflow_dispatch`），版本号留空时自动取北京时间当天
  的下一个序号。
- **发布内容**：Debian 13 + 7.0.10、Debian 13 + 7.3.9、ROCKNIX + 7.0.10 三条线；EDK2 暂不入发版。
- **命名**（`<系统>` 当前是 `debian13` / `rocknix`，`<内核版本号>` 是 `7.0.10` / `7.3.9`）：
  - `boot-<系统>-<内核版本号>.img`：系统启动镜像
  - `rootfs-<系统>-<内核版本号>.simg`：Android sparse，`fastboot flash linux` 线刷
  - `rootfs-<系统>-<内核版本号>.img`：raw ext4，`dd` 写入 linux 分区
  - `rescue-boot-*.img`：**不套上面的命名，单独保留**（诊断 initramfs / USB 串口 shell）
- **资产来源**：默认取 `build.yml`、`build-7.3.9.yml`、`rocknix.yml` 在 `main` 上最近一次成功的 run；
  手动 dispatch 可以用 `build_7010_run` / `build_739_run` / `rocknix_run` 固定来源 run id。
- **2 GiB 限制**：GitHub Release 单个附件上限 2 GiB（2,147,483,648 B）。ROCKNIX 的 rootfs
  （simg 2,250,782,704 B ≈ 2.10 GiB，raw img 约 2,565,865,472 B ≈ 2.39 GiB）超过上限，工作流自动按
  1900 MiB 分卷为 `<原名>.part01`、`<原名>.part02`；其余资产按原名直接上传。下载后
  `cat <原名>.part* > <原名>` 合并。（实现用保守阈值 `2,000,000,000 B`：超过就分卷，留足余量。）
  **分卷只发生在 `release.yml`（`tools/release-assets.sh finalize`）**；`build.yml` /
  `build-7.3.9.yml` / `rocknix.yml` 的 Actions artifact 仍是完整文件，不拆卷。

## 2. 资产清单

| 系统 | 内核 | boot 镜像 | rootfs（fastboot 线刷） | rootfs（raw / dd） | rescue boot（单独保留） |
| --- | --- | --- | --- | --- | --- |
| Debian 13 | 7.0.10 | `boot-debian13-7.0.10.img` | `rootfs-debian13-7.0.10.simg` | `rootfs-debian13-7.0.10.img` | `rescue-boot-v168.img` |
| Debian 13 | 7.3.9 | `boot-debian13-7.3.9.img` | `rootfs-debian13-7.3.9.simg` | `rootfs-debian13-7.3.9.img` | `rescue-boot-v168-7.3.9.img` |
| ROCKNIX | 7.0.10 | `boot-rocknix-7.0.10.img` | `rootfs-rocknix-7.0.10.simg` | `rootfs-rocknix-7.0.10.img` | — |

Release 里另外附：

- `SHA256SUMS`：Release 全部附件的 SHA-256（分卷资产列的是每个分卷的哈希）。
- `release-info.txt`：每条线的来源 run、内核分支与提交、模块数量、逻辑文件名、分卷清单。

### 2.1 与 CI artifact 里文件名的对应

| Release 资产 | 来源 artifact / 文件 | 处理 |
| --- | --- | --- |
| `boot-debian13-7.0.10.img` | `v168-build` / `boot-linux-v168.img` | 改名 |
| `boot-debian13-7.3.9.img` | `v168-build-7.3.9` / `boot-linux-v168-7.3.9.img` | 改名 |
| `boot-rocknix-7.0.10.img` | `v168-rocknix` / `boot-rocknix-v168.img` | 改名 |
| `rootfs-debian13-7.0.10.simg` | `v168-rootfs` / `v168-debian13-rootfs.simg` | 改名 |
| `rootfs-debian13-7.0.10.img` | `v168-rootfs` / `v168-debian13-rootfs.img.gz` | `gzip -dc` 解压成 raw ext4 |
| `rootfs-debian13-7.3.9.simg` | `v168-rootfs-7.3.9` / `v168-debian13-rootfs.simg` | 改名 |
| `rootfs-debian13-7.3.9.img` | `v168-rootfs-7.3.9` / `v168-debian13-rootfs.img.gz` | `gzip -dc` 解压成 raw ext4 |
| `rootfs-rocknix-7.0.10.simg` | `v168-rocknix` / `v168-rocknix-rootfs.simg` | 改名（约 2.10 GiB → 分卷） |
| `rootfs-rocknix-7.0.10.img` | 上面的 `simg` | `simg2img` 转 raw ext4（约 2.39 GiB → 分卷） |
| `rescue-boot-v168.img` | `v168-build` / `rescue-boot-v168.img` | 原名保留 |
| `rescue-boot-v168-7.3.9.img` | `v168-build-7.3.9` / `rescue-boot-v168-7.3.9.img` | 原名保留 |

说明：

- Debian 13 的 `boot-*.img` 是 `boot-linux`（无 initramfs，内核自己按 `root=PARTLABEL=linux` 挂根）；
  `rescue-boot-*.img` 带 initramfs，只进诊断 / 串口 shell，不挂任何分区、不 switch_root。
- ROCKNIX 的 `boot-*.img` 带 ROCKNIX 的 initramfs，由它挂 squashfs 再交给 systemd。
- `rootfs-rocknix-*.img` 由 `simg2img`（Ubuntu/Debian 包 `android-sdk-libsparse-utils`）从 `.simg`
  还原，内容与 `.simg` 相同，只是 raw ext4。

## 3. 怎么发版

### 3.1 推 tag（推荐）

```bash
cd v168-ci
git tag 20261228-1
git push origin 20261228-1
```

tag 名按 `YYYYMMDD-N`（8 位日期 + `-` + 序号，不带 `v`）写；只有匹配 `[0-9]{8}-*` 的 tag 才会触发
release 工作流，其他 tag 不触发。`20261228-abc` 这类 tag 会触发，但 `plan` 的版本号校验会失败并报错。
工作流会取三条线在 `main` 上最近一次成功的构建，整理后创建 GitHub Release `20261228-1`。

### 3.2 手动 dispatch（自动取下一个序号）

Actions → `release` → `Run workflow`：

- `version` 留空：自动取北京时间当天日期 + 已有 tag 的最大序号 + 1（例如当天已有 `20261228-1`，
  这次就是 `20261228-2`）；也可以手动填一个 `YYYYMMDD-N`。
- `prerelease`：勾上则 Release 标记为预发布。
- `dry_run`：只下载 / 整理资产，上传 `release-summary` artifact（`release-info.txt`、`SHA256SUMS`、
  `release-notes.md`，不含大镜像），**不创建 Release**，用于试跑。
- `build_7010_run` / `build_739_run` / `rocknix_run`：可选，指定来源 run id；留空取 `main` 上
  最近一次成功运行。

### 3.3 工作流结构

| job | 作用 |
| --- | --- |
| `plan` | 解析版本号（`YYYYMMDD-N`）、预发布 / dry_run 标记；查询三条线最近一次成功的 run，并确认对应 artifact 存在且未过期 |
| `release` | 安装 `simg2img`；下载三条线的 artifact（每整理完一条就删掉下载目录省磁盘）；用 `tools/release-assets.sh` 改名、生成 raw img、分卷、汇总 `release-info.txt` / `SHA256SUMS` / `release-notes.md`；创建或更新 GitHub Release（同名附件 `--clobber` 覆盖）；`dry_run=true` 时只上传 `release-summary` artifact、不建 Release |

## 4. `tools/release-assets.sh`

发版资产的整理逻辑放在 `tools/release-assets.sh`（只在 release 工作流里调用；本地可用假产物试跑）：

```bash
# 单条线：改名 / gunzip / simg2img / 写 info-<line>.txt
tools/release-assets.sh prepare --line debian-7.0.10 \
  --build-dir dl/debian-7.0.10/build --rootfs-dir dl/debian-7.0.10/rootfs \
  --out dist --source-run 51798924400

# 汇总 release-info.txt；超过 2 GB 的资产在这里分卷；生成 SHA256SUMS
tools/release-assets.sh finalize --dir dist --version 20261228-1

# 生成 Release 说明
tools/release-assets.sh notes --dir dist --version 20261228-1 --out dist/release-notes.md
```

脚本内置的校验（不通过就失败，避免把错版本的产物发出去）：

- Debian 线：`build-info.txt` 的 `kernel_branch` 必须是 `v168-7.0.10` / `v168-7.3.9`；
  `rootfs-info.txt` 的 `kernel_version_for_modules` 必须是 `7.0.10+` / `7.3.9+`。
- ROCKNIX 线：`rocknix-info.txt` 的 `kernel_branch` 必须是 `v168-rocknix-7.0.10`，
  `kernel_release` 必须是 `7.0.10+`。
- 分卷前后核对总字节数一致；`SHA256SUMS` 覆盖输出目录下全部资产。

## 5. 校验与使用

```bash
# 分卷资产先合并（只有超过 2 GiB 的 ROCKNIX rootfs 会分卷）
cat rootfs-rocknix-7.0.10.simg.part* > rootfs-rocknix-7.0.10.simg
cat rootfs-rocknix-7.0.10.img.part*  > rootfs-rocknix-7.0.10.img

# 校验全部附件（分卷也列在 SHA256SUMS 里）
sha256sum -c SHA256SUMS
```

刷机：

```bash
# Debian 13（7.0.10 或 7.3.9 选一条；simg 线刷会覆盖 linux 分区）
fastboot flash linux rootfs-debian13-7.3.9.simg
fastboot flash boot  boot-debian13-7.3.9.img

# 或把 raw ext4 写到 linux 分区（设备上执行）
dd if=rootfs-debian13-7.3.9.img of=/dev/block/by-name/linux bs=4M

# ROCKNIX（会覆盖 linux 分区上的 Debian）
fastboot flash linux rootfs-rocknix-7.0.10.simg
fastboot flash boot  boot-rocknix-7.0.10.img

# rescue：只内存启动，不进系统、不挂分区
fastboot boot rescue-boot-v168.img
```

原厂 LK 的 fastboot sparse 只认 RAW + DONT_CARE，**线刷必须用 `.simg`**；raw `.img` 只用于 `dd`。

## 6. 与各构建工作流的关系

- `build.yml` / `build-7.3.9.yml` / `rocknix.yml` 仍是出包工作流，产物是 Actions artifact；
  它们原有的 `upload_release` 输入（`build-<sha7>`、`rootfs-<sha7>`、`rocknix-<sha7>` 等）保留为
  **临时构建的预发布**，不是正式发版。
- 正式发版只走 `release.yml`：版本号 `YYYYMMDD-N`、统一命名、三条线一起发。
- EDK2（`edk2.yml`）不在 `release.yml` 里；UEFI 镜像仍由 `edk2.yml` 的 `v168-uefi-release` 单独提供。
- `build.yml` 的 push paths 排除了 `tools/release-assets.sh` 和 `tools/README.md`（只给 release 用 / 说明文档，
  改它们不触发内核重建）。

## 7. 已知限制 / 待确认

1. **ROCKNIX rootfs 超过 2 GiB（已确认）**：当前按 1900 MiB 分卷上传（`.part01` / `.part02`），用户需要先
   `cat` 合并。**2026-12-28 用户确认可以分卷**，不再走精简镜像 / 外部存储方案。
2. **系统名**：当前用 `debian13`、`rocknix`（与现有 `v168-debian13-rootfs.simg` 等命名一致）。
   如果希望用 `debian` 或带发行版版本号的其他写法，改 `tools/release-assets.sh` 的映射即可。
3. **来源选择**：默认取 `main` 上最近一次成功的构建；发版前请确认三条线的构建都是想发的那一版
   （可用 run id 固定来源）。release 工作流不会重新编译内核 / rootfs。
4. **首发已完成**：2026-12-28 正式发布 **`20261228-1`**（release run `52214729952`，tag 指向 `2d306f7`，
   https://github.com/kesry-mobile/v168-ci/releases/tag/20261228-1），15 个附件全部 uploaded。此前
   `dry_run` 为 run `52211870018`（来源 run `51798924400` / `51602897968` / `52121198057`），资产命名、
   `gzip -dc`、`simg2img`、分卷（ROCKNIX simg 2,250,782,704 B、raw 2,565,865,472 B 各 2 卷）、
   `SHA256SUMS`（14 项）均符合预期。后续按 `YYYYMMDD-N` 继续发版。
