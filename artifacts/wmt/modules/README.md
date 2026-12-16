# modules/ — 原机内核模块（本目录为空，原因如下）

**结论：`android/system.img` 中不存在 `/system/lib/modules/`，也没有任何 `.ko` 文件；
`android/` 下全部 16 个分区镜像（含 boot.img、protect1/2、secro、nvram 等）里都搜不到
`mtk_wmt_detect`、`vermagic=` 或 `.ko` 文件名，因此无法提取模块清单与 vermagic。**

## 证据

| 检查 | 结果 |
| --- | --- |
| `debugfs -R "ls -l /lib" android/system.img` | 无 `modules` 条目；`debugfs -R "stat /lib/modules"` → `File not found by ext2_lookup` |
| 递归遍历整个 ext4（553 个目录、3715 个条目，脚本 `temp/wmt-userspace-b/walk.py`） | 文件名以 `.ko` 结尾的条目：0 个 |
| `grep -a 'vermagic=' android/*.img` | 全部 16 个镜像均为 0 |
| `grep -a 'mtk_wmt_detect' android/*.img` | 全部 16 个镜像均为 0 |
| `grep -a 'mtk_wmt_detect' v168-ci/artifacts/boot/ramdisk.bin` 解包后的 ramdisk | 0（ramdisk 里也没有 .ko，只有 rc 里的 insmod 行） |

## 那 `insmod /system/lib/modules/mtk_wmt_detect.ko` 怎么办？

ramdisk 里有两份 project rc：

- `factory_init.project.rc`（工厂/测试模式）里确实有未注释的
  `insmod /system/lib/modules/mtk_wmt_detect.ko`，其余 `mtk_hif_sdio/mtk_stp_*/mtk_fm_*/mtk_wmt_wifi`
  全部注释掉；
- `init.project.rc`（正常启动，被 `init.mt6735.rc` 第 3 行 `import`）里整段 `insmod` 都被注释掉，
  **没有 `mtk_wmt_detect.ko` 这一行**，只保留 `mknod /dev/wmtWifi c 153 0`。

所以即使不讨论「文件不存在」，正常启动路径也从未尝试 insmod 任何模块；而 factory 路径的
`insmod mtk_wmt_detect.ko` 会因文件缺失而失败，但内核里 detect 驱动已 built-in，
`/dev/wmtdetect` 由内建驱动 `device_create(..., "wmtdetect")` 创建，不依赖该模块。

更直接的证据来自原机内核 `Image`（`temp/re/stock-Image.bin`，由 `boot.img` 的 zImage 解压）：
其中包含 detect 驱动的代码/字符串，说明 **wmt_detect 是 built-in，不是模块**：

- `WMT-DETECT`（日志 tag）出现 49 次；`mtk_wcn_detect`（`WMT_DETECT_DRVIER_NAME`）出现 1 次
- 符号名：`wmt_detect_driver_init`、`wmt_detect_driver_exit`、`wmt_detect_open/read/write/close`、
  `wmt_detect_unlocked_ioctl`、`wmt_detect_ext_chip_pwr_on/off`、`wmt_detect_ext_chip_detect`、
  `wmt_detect_read_ext_cmb_status`、`sdio_detect_do_autok`、`do_connectivity_driver_init`
- 与参考源码 `temp/mtk-lcm/.../common/common_detect/wmt_detect.c` 的日志 tag / 函数一致

同理，`WMT`（stpwmt）、STP、GPS（stpgps）、BT（stpbt）、FM、WLAN gen2、`wmtWifi`
都在原机内核 `Image` 里出现（`stpwmt`/`stpgps`/`stpbt`/`wmtWifi`/`WLAN-GEN2` 等字符串），
即全部 built-in，这与 `init.project.rc` 把其它 `insmod` 全部注释掉一致。

## 内核版本 / vermagic 等价信息

原机内核 `Image` 的版本串：

```
Linux version 3.18.19 (server@droi) (gcc version 4.8 (GCC) ) #1 SMP PREEMPT Mon Sep 11 18:59:11 CST 2017
```

因此若日后要为该内核构建模块，vermagic 应为
`3.18.19 SMP preempt mod_unload ARMv7 p2v8`（按 3.18 ARM 默认 `MODULE_ARCH_VERMAGIC` 推断；
**没有 .ko 可实测，属推断**）。`/bin/insmod` 存在（指向 toybox 的符号链接），但没有任何可加载的模块文件。

## 结论（对移植的含义）

- 不存在「原机模块清单 / vermagic 清单」可提取；主线的 WMT/STP/GPS/BT/WLAN 驱动需要按
  `temp/mtk-lcm` 参考源码与 `temp/re/stock-Image.bin` 反推的接口自行实现或复用 MTK 开源驱动。
- 原机 `init.project.rc` 的 `insmod` 行对 WMT 相关全部是注释/无效的，可忽略。
