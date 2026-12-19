# zimage64 shim（V168 定制）

上游：<https://gitlab.com/sleirsgoevy/zimage64>（Copyright 2025 Sonya Sireneva，GPL-2.0，见 `COPYING`）。
子模块：`uzlib`（<https://github.com/pfalcon/uzlib>）、`udt`（<https://gitlab.com/sleirsgoevy/udt>）。

V168 的用法（原厂 LK 不改，`fastboot boot` / `flash boot` 都行）：

1. `mkzimage64 Image out.kernel out.dtb` → `out.kernel` = 32 位入口的 shim（`_start` 在
   `0x40200000`，见 `link.x`）+ zlib(Image) + 追加 DTB（dtb 偏移回填在头 `0x2c`）；
2. `pack_bootimg --kernel-addr 0x40200000 --ramdisk-addr 0x44000000 --tags-addr 0x4e000000
   --page-size 2048`，kernel 段就是 `out.kernel`；
3. DTB 的 `/chosen` 要有 `zimage64,cmdline-override`（内核真正用的 cmdline）和
   `linux,initrd-start/end`（= ramdisk_addr 与 initramfs 字节数）；
4. LK 按 32 位协议跳进 `kernel_addr` → shim 用 `smc 0x82000200`（r4=1）切 AArch64 →
   arm 看门狗 120 s（TOPRGU `0x10212000`）→ 开 MMU 解压 Image → 关 MMU/清 cache →
   跳进 AArch64 内核（x0 = 自带 DTB）。

## 对上游 `main.c` 的改动（+40 行）

| 改动 | 作用 |
| --- | --- |
| `dtb_off = *(u32*)(_start + 0x2c)` 覆盖 `dt` | 用镜像自带的 DTB，不用 LK 传的 |
| `wdt_arm(120)`（`0x10212000`：STATUS=3 → MODE=KEY\|EN=0 → LENGTH → RST=0x1971 → MODE=KEY\|EN） | 内核没接管时 120 s 自愈 |
| `disable_mmu(_start…)` + `disable_mmu(dst…)` | 两个区都清 cache 再关 MMU |

其余文件（`crt.S`、`mmu.c`、`dt.c`、`mkzimage64.c`、`uzlib/`、`udt/`、`isystem/`）保持上游原样。
构建：`make CC=aarch64-linux-gnu-gcc READELF=aarch64-linux-gnu-readelf OBJCOPY=aarch64-linux-gnu-objcopy`
（需要宿主 `gcc` + `zlib1g-dev` 编 `mkzimage64`）。
