# v168-ci

V168 移植项目的主仓库：只负责「文档 + 流程 + 自动化」，不存放内核与 edk2 源码（分别在 [kernel](https://github.com/kesry-mobile/kernel)、[edk2](https://github.com/kesry-mobile/edk2) 仓库）。

设备：V168（MediaTek MT6737T / Android 6 / 32 位 ARM / 2 GB + 16 GB）。

## 职责

| 范围 | 内容 |
| --- | --- |
| 移植文档 | 设备信息、分区备份说明、阶段计划、移植笔记（`docs/`） |
| 工作流 | 构建、打包、刷机、回滚的操作步骤（`workflows/`） |
| 脚本 | boot.img 解包/打包、分区镜像处理、工具封装（`scripts/`） |
| CI/CD | GitHub Actions：内核与镜像构建、产物归档、Release |

## 目录规划

```
docs/            移植文档与笔记
workflows/       可执行的操作流程
scripts/         打包、解包、刷机脚本
.github/         CI 工作流
```

目录在对应内容落地时创建；当前仓库只有本 README 与 `.gitignore`。

## 约定

- 不提交：内核源码、edk2 源码、凭据（token/密钥）、大体积临时文件。
- 原机分区备份是工作区物料，默认不入库；确需归档时单独评审（工作区根目录整体规划文档的待确认事项里记有 Git LFS 方案）。
- 脚本里禁止硬编码 token，凭据只从本地 `security/github_token` 读取。
- 提交信息：`<area>: <summary>`，例如 `docs: 添加分区表说明`、`ci: 内核构建工作流`。

## 本地凭据

克隆本仓库后执行一次，之后 push 免密（只影响本仓库）：

```bash
git config --local credential.helper store
```

token 放在工作区的 `security/github_token`，不要写进任何被提交的文件。
