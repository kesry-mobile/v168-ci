# 12 · 内核换代：按 v168-7.0.10 的差异重建 v168-7.3.9

- 日期：2026-12-24
- 分支：kernel `v168-7.3.9` = `034604896`（重建后含 `scoped_with_init_fs()` 固件读取修复；旧分支头 `404cd0715` 备份在 `backup/v168-7.3.9-20261224`）
- 配套：v168-ci `.github/workflows/build-7.3.9.yml`（artifact 名字带 `-7.3.9`）
- 状态：**CI 编译通过、出包成功**（run `51496322192`）；**还没有上过真机**（见第 6 节）

## 1. 结论

`v168-7.3.9` 现在 = **上游 7.3.9 + v168-7.0.10 相对上游的全部差异**（按 7.3.9 的接口做了适配）。
旧的 7.3.9 分支（12 月 16–19 日的第一次尝试：只有连通性移植、暂停的 ccci 和已回退的调试探针，
没有 MT6735 的设备树 / pinctrl / 稳压器 / mmsys 时钟，从未启动过）已被整条替换。

## 2. 差异怎么算

**基准必须是 kernel.org 的原包，不是分支里那个叫「上游基线」的提交。** 这次核对出两个事实：

1. `v168-7.0.10` 的基线提交 `ebcaed86a`（说明写的是「linux 7.0.10: 上游源码基线」）**不是纯上游**：
   相对 `linux-7.0.10.tar.xz` 多出 61 个文件、少 2 个。多出来的是 MT6735 / MT6328 的社区支持集
   （`mt6735.dtsi`、`mt6328.dtsi`、`pinctrl-mt6735`、`mt6328-regulator`、`clk-mt6735-mmsys`、
   `mtk-pmic-wrap.c` 的 MT6328 支持、一组 dt-bindings 头，以及两块参考板的设备树和面板 / 电量计驱动）。
2. 上游 7.3.9 原包**同样没有**这些文件——主线至今只合入了 MT6735 的时钟驱动、电源域和 MT6328 的 MFD 头。
   所以 V168 设备树依赖的这批文件属于「相对主线的差异」，换版本时要一起带走。

以原包为基准的整树差异：**426 个文件**（新增 342、修改 82、删除 2）。其中 61 个在基线提交里，
其余 365 个来自 34 个 V168 提交（第三方 PR #1 的 11 个 + 后续 23 个）。

复现（把原包做成 git tree 对象，就能用 git 直接 diff / 三方合并）：

```bash
cd kernel
curl -LO https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-7.0.10.tar.xz
unxz -c linux-7.0.10.tar.xz | tar -x -C /tmp/up && cd /tmp/up/linux-7.0.10
export GIT_INDEX_FILE=/tmp/idx.upstream GIT_DIR=/path/to/kernel/.git
git read-tree --empty && git --work-tree=. add -A -f . && git write-tree   # → 上游 7.0.10 的 tree
git diff-tree -r --stat <上游 tree> origin/v168-7.0.10                     # → 426 个文件
```

原包校验：`linux-7.0.10.tar.xz` sha256 `094977eb…32dc`，`linux-7.3.9.tar.xz` sha256 `0b4e36af…34ae`
（与 kernel.org 的 `sha256sums.asc` 一致）。

## 3. 重建步骤（下次换版本照做）

1. **保留上游基线提交。** `v168-7.3.9` 的 7 个批次提交（`b42f35598`…`b2f9b5596`）与原包逐文件核对一致，
   只缺被 `.gitignore` 的 `.*` 规则忽略的 `Documentation/.renames.txt`（只有 get_maintainer 用，不影响）。
2. **让 git 用真上游做三方合并的基准。** 本地造三个参照提交（不推送）：`UPC`（tree = 上游 7.0.10）、
   `EBC`（tree = `ebcaed86a`，父 = `UPC`，代表社区支持集）、`B7`（tree = 上游 7.3.9，父 = `UPC`）。
   从 `B7` 起新建分支，`git cherry-pick -x EBC`，再 `git cherry-pick -x ebcaed86a..origin/v168-7.0.10`
   （范围里的合并提交会被跳过；最后一个提交 ce14f4511 若被序列器丢掉，单独补 pick）。
3. **解决冲突**（第 4 节），每个提交解决后 `git cherry-pick --continue`。
4. **挂回基线提交：** `git rebase --onto b2f9b5596 <B7> <新分支>`。
5. **校验整树：** 真实差异里的 342 个新增文件在新分支里全部存在；逐个比对 blob，除有意采用上游版本的文件外
   应与 `v168-7.0.10` 完全一致。
6. **CI 编译**（`build-7.3.9.yml`，`make -k` 把错误一次报全），按报错做接口适配（第 4 节），直到出包。
   这次三轮：第 1 轮 run `51490858980` 报 1 个错（`strncpy`），第 2 轮 run `51493295669` 报 3 类错
   （`of_gpio.h`、`drm_panel_init`、cfg80211 签名），第 3 轮 run `51496322192` 全绿。
7. **替换远端分支：** 旧分支头先推一个 `backup/…` 分支，再 `git push --force` 新分支到 `v168-<版本>`。

## 4. 7.0.10 → 7.3.9 的冲突与接口适配清单

| 位置 | 上游 7.1–7.3 的变化 | 处理 |
| --- | --- | --- |
| `mtk_dsi.c` | `DRM_ERROR` 等改成 `drm_err(drm, …)`；`wait_event_interruptible_timeout` → `wait_event_timeout`（中断处理改 `wake_up`）；`lane_ready` / `clk_hs_mode` 挪到 bridge 使能路径；去掉 `drm_connector_attach_encoder`；视频模式下的写传输改为恢复视频模式并返回写入长度 | 日志与等待跟上游；V168 的 CMD_DONE\|VM_DONE 标志、切换后启动引擎、`nostart_once` 故障注入、写传输只在 `dsi->enabled` 时恢复视频模式（V168 实测行为）保留 |
| `mtk_crtc.c/.h` | `struct drm_atomic_state` 改名 `struct drm_atomic_commit`（commit tail 及所有 `*_atomic_*` 回调） | V168 自己的 `mtk_atomic_commit_tail()` / `v168_wait_for_vblanks()` 签名跟着改 |
| `mc3230.c` | `i2c_device_id` 改用指定初始化符 | 加 `mc3xxx` 条目时按上游写法 |
| `drivers/power/supply/{Kconfig,Makefile}` | 文件末尾新增了别的驱动（MACSMC 等） | 两边都保留 |
| `drivers/misc/Makefile` | 末尾新增 `issei/` | 两边都保留 |
| `s2mu005` 电量计（社区集） | 上游已自行合入同一驱动 | 采用上游 7.3.9 的版本 |
| `mediatek,mt6795-pinctrl.yaml` | 社区树删掉了它（与 MT6735 无关） | 保留上游 7.3.9 的文件 |
| WMT `mtk_btif_exp.c`、`osal.c` | `strncpy()` 从 `linux/string.h` 删除 | `osal_strncpy()` 改用 `strscpy` 实现（保留签名），用户名拷贝改 `strscpy` |
| WMT `wmt_gpio.h` | `linux/of_gpio.h` 与 `of_get_named_gpio()` 删除 | 用 `fwnode_gpiod_get_index()` + `desc_to_gpio()` 补同语义的 static inline |
| WLAN gen2 `gl_cfg80211.*`、`gl_p2p_cfg80211.c`、`gl_p2p_ioctl.h`、`gl_p2p_kal.c` | `cfg80211_ops` 的 add_key / get_key / del_key / set_default_mgmt_key / get_station / change_station / add_station / del_station 第一个参数改成 `struct wireless_dev *`；`remain_on_channel` / `mgmt_tx` 的 cookie 从 `u64 *` 改成按值，`remain_on_channel` 多了 `const u8 *rx_addr`；`cfg80211_new_sta()` / `cfg80211_del_sta()` 第一个参数改成 `wireless_dev` | 签名跟着改（这些函数体不用 ndev）；驱动不再自己生成 cookie，直接用核心下发的值上报事件；`new_sta` / `del_sta` 传 `dev->ieee80211_ptr` |
| `panel-samsung-s6d78a0`（社区集，参考板面板） | `drm_panel_init()` 删除 | 改用 `devm_drm_panel_alloc()` |
| 内核线程读 `/etc/firmware`（实机才发现） | `chroot_fs_refs()` 跳过 `PF_KTHREAD`，kthreadd 系内核线程的 `fs->root` 停在换根前的旧 rootfs，`filp_open("/etc/firmware/...")` 在 `mtk_wmtd` 里返回 `-ENOENT`（用户态 `wmtctl` 却读得到），WMT 上电失败 | `wmt_dev.c`（读配置/patch/文件存在性）、`gl_kal.c`（固件与 `kalFileOpen`）、`platform.c`（NVRAM 读写）用上游提供的 `scoped_with_init_fs()` 包 `filp_open`（kernel `20c644526`，只改 `v168-7.3.9`；实机出包验证 run `51583480201` 全绿） |

## 5. 出包工作流 `build-7.3.9.yml`

与 `build.yml`（7.0.10）同一套步骤，差别：

- 内核分支默认 `v168-7.3.9`；**ccache 单独一份**：key 固定为 `ccache-<OS>-v168-7.3.9-<defconfig 哈希>`，
  只回退到同一标签的前缀；`build.yml` 也去掉了通配前缀回退。两条内核线的缓存互不恢复、互不混用。
- artifact：`v168-build-7.3.9`、`v168-modules-7.3.9`、（可选）`v168-rootfs-7.3.9`；
  镜像文件名 `rescue-boot-v168-7.3.9.img`、`boot-linux-v168-7.3.9.img`。
- 内核用 `make -k` 编译：换版本后的第一轮把编译错误一次报全。
- initramfs 里的模块目录是 `/lib/modules/7.3.9/`（`initfs/build-prod.sh --kver`；`init` 按 `/lib/modules/*/` 找模块，不再写死版本号）。
- Debian 13 rootfs 一起出：`rootfs` job 依赖 `build`，artifact `v168-rootfs-7.3.9`（模块是 7.3.9 的，基础 chroot 缓存与 7.0.10 线共用——那份缓存与内核无关）。

两个工作流的步骤内容是重复的，改出包逻辑时两边一起改；7.3.9 实机跑通、7.0.10 退役后合成一份。

## 6. 现状与下一步

- CI（run `51496322192`，内核 `ac2445e88`，`v168_defconfig`）：`Image` 19,216,392 B（7.0.10 是 18,212,872 B）、
   `v168.dtb` 28,803 B、模块 295 个（7.0.10 是 297）、initramfs 13 个 `.ko` 在 `/lib/modules/7.3.9/`；
   `rescue-boot-v168-7.3.9.img` 14,196,736 B（sha256 `c24d8b86e3ee…`，boot 分区上限 16 MiB）、
   `boot-linux-v168-7.3.9.img` 8,081,408 B（sha256 `1c360c901c7b…`）；boot 头部校验与原机黄金回环都通过。
   ccache 是 7.3.9 单独的新缓存（`cache-hit=false`，首轮冷编译约 17 分钟）。
- 推到 `v168-7.3.9` 之后在该分支上再跑了一次带 rootfs 的完整运行（run `51500638743`，两个 job 都绿）：
  `v168-rootfs-7.3.9` 里 `v168-debian13-rootfs.simg` 591,569,632 B（sha256 `c41df0955897…`）、
  `v168-debian13-rootfs.img.gz` 252,963,369 B（sha256 `9dadacb8b3a6…`），模块 295 个装在 `/lib/modules/7.3.9+/`，
  WMT 固件 15 个文件、WIFI NVRAM、USTC apt 源与 7.0.10 线一致。
- **未上真机。** 验证顺序：`fastboot boot rescue-boot-v168-7.3.9.img`（带 initramfs，不挂分区）看能否进
  initramfs 的串口 shell；再 `fastboot boot boot-linux-v168-7.3.9.img` 引导 eMMC 上现有的 Debian 13
  （里面的模块是 7.0.10 的，Wi-Fi / 蓝牙等需要模块的功能要刷 `v168-rootfs-7.3.9` 里的 rootfs 才能用）。
- 换内核后第一次启动要和 7.3.9 之前的开机日志逐项比对（CPU 数、内存、eMMC、面板 / fbcon、USB 串口与网络），
  有差异按第 4 节的接口清单先查。
