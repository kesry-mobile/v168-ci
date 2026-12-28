# 12 · 内核换代：按 v168-7.0.10 的差异重建 v168-7.3.9

- 日期：2026-12-24
- 分支：kernel `v168-7.3.9` = `955ee4720`（重建 + `scoped_with_init_fs()` 固件读取修复 + `u_serial` 慢关机修复；旧分支头 `404cd0715` 备份在 `backup/v168-7.3.9-20261224`）
- 配套：v168-ci `.github/workflows/build-7.3.9.yml`（artifact 名字带 `-7.3.9`）
- 状态：**已上真机**：能启动 Debian 13（USB 网络正常），**Wi-Fi 实机正常**；`reboot` 慢关机（~110 秒）根因已定位并在内核修复（见第 6 节），重启耗时待新包复测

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
- 正式发版（`release.yml`）里的文件名：`boot-debian13-7.3.9.img`、`rootfs-debian13-7.3.9.simg`、
  `rootfs-debian13-7.3.9.img`，rescue 仍单独保留 `rescue-boot-v168-7.3.9.img`；见 [14-release.md](14-release.md)。
- 内核用普通 `make` 编译，与 `build.yml` 相同（首轮排错期的 `make -k` 已去掉）。
- initramfs 里的模块目录是 `/lib/modules/7.3.9/`（`initfs/build-prod.sh --kver`；`init` 按 `/lib/modules/*/` 找模块，不再写死版本号）。
- Debian 13 rootfs 一起出：`rootfs` job 依赖 `build`，artifact `v168-rootfs-7.3.9`（模块是 7.3.9 的，基础 chroot 缓存与 7.0.10 线共用——那份缓存与内核无关）。

两个工作流的步骤内容是重复的，改出包逻辑时两边一起改；7.3.9 实机跑通、7.0.10 退役后合成一份。

## 6. 实机验证记录与下一步

### 6.1 首次上机与 Wi-Fi 修复（已实机验证通过）

- 首轮出包（run `51496322192`，内核 `ac2445e88`）：`Image` 19,216,392 B、模块 295 个、`rescue-boot-v168-7.3.9.img` 14,196,736 B、`boot-linux-v168-7.3.9.img` 8,081,408 B，boot 头部校验与原机黄金回环通过。
- 7.3.9 第一次实机启动（run `51500638743` 包）：能进 Debian 13、USB 网络（`usb0` 10.42.2.2）可用，但 **Wi-Fi 上电失败**（`wmtctl wifi on` 写 `/dev/wmtWifi` 报 EIO）。日志：内核里 `/etc/firmware/WMT_SOC.cfg` 与 patch 文件 `filp_open` 返回 `-2`（`-ENOENT`），用户态 `wmtctl` 却读得到。
- 根因（设备侧核实）：`readlink /proc/<mtk_wmtd>/root` 显示 `/`，但 `ls /proc/<mtk_wmtd>/root/etc/firmware` 不存在——7.3.x 上游 `chroot_fs_refs()` 跳过 `PF_KTHREAD`，kthreadd 系内核线程的 `fs->root` 停在换根后被卸载的旧 rootfs（`d_path` 也显示 `/`）。
- 修复（kernel `20c644526` + `034604896` 修 include 笔误）：WMT 与 Wi-Fi 驱动里所有 `filp_open` 改用上游 `scoped_with_init_fs()` 包路径解析。
- **实机结果（run `51583480201` 包，内核 `034604896`）**：重刷后 7.3.9 正常启动到 Debian 13，`wlan0` 出现（`192.168.1.16`、NM 自动连接），**Wi-Fi 正常可用**；模块来自 `v168-rootfs-7.3.9`（`/lib/modules/7.3.9+/`，295 个）。`rescue-boot-v168-7.3.9.img` sha256 `9949e688…`、`boot-linux-v168-7.3.9.img` sha256 `a91a59a5…`。
- **未定性偶发项（保留观察）**：有一次启动出现屏幕 fbcon 字呈竖条花字、PC 上完全不枚举 USB 设备（无 RNDIS、无 ACM）；重刷一次即恢复（用户判断为偶发）。**未复现定位，不记为已修**；若再出现，用 pstore（`ramoops` 已确认注册成功）或另一颗系统挂载 rootfs 取日志。

### 6.2 reboot 很久才进充电界面 / 关机慢（已定位并在内核修复，待新包复测）

**现象**：`reboot` 后要过很久才到充电界面。进充电界面本身是预期的——`fastboot boot` 只进内存、不写 boot 分区，boot 分区里仍是原厂 Android（已核对 `/dev/mmcblk1p7` sha256 与原机 `android/boot.img` 完全一致）。

**取证（持久 journal，纯只读取证，未写分区）**：

- 关机流程本身正常走完（14:06:20 `Reached target reboot.target` → `Shutting down.`），无 D 状态卡死进程。
- 但耗时约 **108 秒**（14:04:32 开始关机 → 14:06:20 `Shutting down`），且 **PID 1（`systemd`）每打一条状态都间隔约 1 秒**，而同时段用户态 `systemd[334]` 1 秒内能出 5 条日志。7.0.10 在 progress 第 96 条中关机约 23 秒。

**根因（本机实测确认）**：

1. 7.3.9 上 7.0.10 当年的三处防串口登录加固与 `GS_CLOSE_TIMEOUT=1` 全部已在，问题不在这三处。
2. 当 PC 只开 USB 网络（`usb0` RNDIS）SSH、**没开串口软件读 `ttyACM*`** 时，主机 CDC-ACM 不下发读 URB，设备端 16 个 USB TX 请求（`QUEUE_SIZE`）一直挂在 `write_started` 上，8 KB 的 `port_write_buf` 也堆满：
   - `gs_close()` 只看 `kfifo_len > 0` 就等 `drain_wait` 超时（1 秒），每次都必然超时——关机写几十上百条 unit 状态就是 ~90 次白等；
   - `gs_write()` 在缓冲满时 `kfifo_in` 返回 0、`write_room` 返回 0，`n_tty_write` 便睡到 `write_wait` 上——实测写 16 KB 卡满 4 秒未返回、写 32 KB 超 60 秒未返回（`user+sys` 仅几毫秒，纯睡内核）。
3. 7.0.10 当时把 `GS_CLOSE_TIMEOUT` 15→1 只缩短了单次 close 的等待，没有处理「TX 已挂死不流动」的情况。

**修复（kernel `955ee4720`，只改 `v168-7.3.9` 的 `u_serial.c`）**：

- `gs_close`：只在 `write_started < QUEUE_SIZE`（TX 还能流动）时做排空等待；挂满时直接清缓冲关闭。
- `gs_write` / `gs_write_room`：缓冲满时丢弃最旧的未发字节腾出空间，`write_room` 保底非零，不再让 `n_tty_write` 睡死。

### 6.3 下一步

- 已出包：CI run `51602897968`（内核 `955ee4720`）build job 全绿，`v168-build-7.3.9` 里 `boot-linux-v168-7.3.9.img` 8,083,456 B（sha256 `9cc3ae1233a9cc0a…`）、`rescue-boot-v168-7.3.9.img` 14,200,832 B（`36be9398b3fb50df…`）。复测方法：`fastboot boot boot-linux-v168-7.3.9.img`（只进内存、不写 boot 分区），进去后只开 USB 网络 SSH（不读串口）执行 `reboot` 计时； `reboot`：确认「发 reboot → 开始真正复位进充电界面」的时间降到秒级（之前 ~110 秒）。注意 boot 分区未写 Linux 时，复位后进原厂 Android / 充电界面是正常链路行为。
- 7.3.9 上其余外设与 7.0.10 逐项核对（蓝牙、GPS、音频、触控、充电/电池、KVM、Docker netfilter、休眠）。
- 用户决定是否把 7.3.9 作为主线、7.0.10 线与 `build.yml` 何时退役；决定后合成一份参数化工作流。
