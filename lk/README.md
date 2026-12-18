# lk · V168 的 64 位引导 LK（lk_64.bin）

> **⚠️ 已弃用（2026-12-17）：本目录的「重建 LK」路线不再使用。**
> 实机刷入重建的 `lk_64.bin` 会反复重启（板级差异），已深刷回原机 `android/lk.img`。
> 当前路线是 **直接 patch 原机 LK 二进制**：
> - `fastboot flash boot`（boot 分区 cmdline 为 `64N2`）：原机 LK 的 K64 路径本身可用，
>   配合裁剪后的 23 MiB `Image` **无需任何 patch**；
> - `fastboot boot` 引导 arm64：需 patch 原机 LK 的 `cmd_boot`（它不设置 64 位标志，
>   见 `docs/1-lk-boot-64bit.md` 末节）。
> 下面的内容仅作历史记录保留。

## 当前路线：`lk-patch`（patch 原机 LK，不重建）

| 路径 | 内容 |
| --- | --- |
| `patch_stock_lk.py` | 给原机 `android/lk.img` 打最小二进制补丁：`cmd_boot` 里插入 Thumb 桩，按下载 boot.img 的 cmdline 第三段（`64`/`32`）设置 64 位标志 `0x41E581B0` |
| `../artifacts/lk/lk-stock.img` | 原机 LK 输入副本（sha256 `e88f786b…7877`） |
| `../.github/workflows/lk-patch.yml` | CI：校验输入 → 打补丁 → capstone 反汇编校验 → 上传 artifact `lk-patched` |

补丁细节与刷写/回滚见 `docs/1-lk-boot-64bit.md` 末节「原机 LK 二进制补丁」。

### 两个 LK 产物（2026-12-18）

| 产物 | 生成方式 | 大小 | sha256 |
| --- | --- | --- | --- |
| `lk-community-dualmode.bin` | `lk.yml` 重建（run `50209801913`，`dual_mode=true`，v168-ci `7984fe6`） | 327,680 B | `8a618d046125afa764f7a66388cf2f13083f74c75545f60a1e95d61295a603fc` |
| `lk-patched-stock.img` | `lk-patch` 工作流（run `50208182139`，v168-ci `ca50e82`） | 524,288 B | `0bbdfe8bb220936943e1e7eaf8da139d2e851bfaf6acf124f4c46a657ee184c6` |

（工作区 `lk_out/` 里各存一份，`lk_out/README.md` 有对比与刷写/回滚命令。）

`fastboot flash boot`（boot 分区 cmdline `64N2`）**不需要**本补丁；它只为 `fastboot boot` 引导 arm64 服务。

本目录负责「重新构建 V168（MT6737T，**64 位 SoC**；原厂 Android 6 为 32 位）能引导 AArch64 内核的 LK」：

| 路径 | 内容 |
| --- | --- |
| `patches/*.patch` | 对 LK 源码（`linux/bootloader/lk`）的补丁集，5 个（bootopt 解析、K64 重定位、FORCE 开关、gcc10 `-fcommon`、关 SSP） |
| `dual-mode.py` | 双启动补丁脚本（在 patches 之后运行）：按内核镜像真实类型自动选 32/64 位，并让 `fastboot boot` 的 64 位路径可用 |
| `../.github/workflows/lk.yml` | GitHub Actions：拉源码 → 打补丁 → `make` → 产出 `lk_64.bin` + sha256 + build-info |
| 本文 | 源码/commit 选择、构建方式、补丁说明、刷写与回滚、风险与待实机验证项 |

背景与实机结论见 [docs/1-lk-boot-64bit.md](../docs/1-lk-boot-64bit.md)：原机 LK **实测不能**引导 64 位内核，本目录是「换掉 LK 里的 64 位判断/加载缺陷，单独出一个 `lk_64.bin`」这条路线的实现。

> 状态（2026-12-16）：
> - CI #1（run 49729658964 / job 153192491844，commit 202b568）**失败**：DCT 头生成阶段
>   `DrvGen` 解析 `codegen.dws` 失败（该文件是**老的二进制 MDRV 格式**），内部回退
>   `scripts/dct/old_dct/DrvGen` 时因 sparse-checkout 把 `old_dct/**` 排掉而报
>   `error no: 2`(ENOENT)，于是 `cust_kpd.h` 等生成头缺失。
>   → 已修：sparse 保留 `old_dct/**`、统一 UTF-8 locale、增加「预生成 DCT 头 + 回退诊断」
>   步骤和 `DRVGEN_TOOL` 包装脚本（新版失败直接调 old_dct），详见 §3.3。
> - CI #2（run 49730942830 / job 153196667428，commit 72afb62）：**drvgen 步骤成功**
>   （old DCT 回退生效，`build-…/inc/cust_kpd.h` 生成），全部 `.o` **编译通过**；只在最后
>   链接阶段失败，原因是 GCC 13 默认 `-fno-common` 与 2017 年头文件里的变量定义冲突
>   （69 行 `multiple definition of gpio_mutex / is_bdp / rx_bd_list …`）。
>   → 已修：新增 `0004-project-add-fcommon-for-gcc10plus.patch`（project mk 里 `CFLAGS += -fcommon`）。
> - CI #3（run 49731717786 / job 153199150890，commit 1c398fe）：`-fcommon` 生效、
>   `multiple definition` 消失；链接只剩 `undefined reference to __stack_chk_fail / __stack_chk_guard`
>   （138 / 147 处，全部来自我们自己的 `.o`）——Ubuntu 的 `gcc-arm-linux-gnueabi` 发行版默认开
>   `-fstack-protector-strong`（`--enable-default-ssp`），而 LK 自带 libc、不链 libssp。
>   → 已修：新增 `0005-project-disable-stack-protector.patch`（project mk 里 `CFLAGS += -fno-stack-protector`；
>   链接是直接调 `ld.bfd`，gcc 专用选项不能塞 LDFLAGS）。
> - CI #4（run 49732477873，commit 71506ca）：**构建成功**，产物 `lk_64.bin` 327,344 B
>   （sha256 `08534036…d995`），含 `[LK]jump to K64` / `[V168]` 标记，不再含
>   `64 bit kernel can't boot`；实机刷入后**没有 logo**，但 fastboot 仍可用（见 §6）。
> - 2026-12-17 **双启动版构建成功**（lk run `49829558153`，commit `300b584`）：`lk_64.bin`
>   327,680 B，sha256 `908b0dfc026aa96a791c5ffcbc16db9dbd6b0e77189991b58867cf35d518e299`；
>   build-info `dual_mode: true`。
> - 2026-12-17 新增双启动支持（`dual-mode.py`，workflow 输入 `dual_mode` 默认开）：
>   LK 按内核镜像前几个字节判断 32/64 位（gzip/arm64 Image → 64 位；ARM zImage → 32 位），
>   同一份 LK 既能启动原厂 32 位 `boot.img`，也能启动/`fastboot boot` 我们的 arm64 `boot.img`。
>   另加 `lk_lcm` 输入，可覆盖 `CUSTOM_LK_LCM`（V168 原厂是 NT35521，见 §6）。

---

## 0.2.3 MEMBASE=0x4FF00000 产物（错误方向，勿刷）

lk run `49837012815` 的 `lk_64.bin`（327,664 B，sha256 `6df92bef…`）确实按
`0x4FF00000` 链接成功、基址断言通过，但**原机 LK 的真实基址是 0x41E00000**
（见 §0.2.1 校准），所以这个产物**不要刷入**。`lk_membase` 输入保留仅作实验用途，
默认已改回空（= 工程默认 0x41E00000）。

## 0.2 实机结果：重建 LK 会反复重启（2026-12-17，重要）

实机刷入 `lk_64.bin`（含双启动版）后**没有 logo、反复重启**，已用 SP Flash Tool 深刷
`android/lk.img` 恢复原机 LK。结论：用 `SoCXin/MT6737`（通用参考板工程 `bd6737t_65_b_m0`）
重建的 LK 与 V168 实机**不兼容**，问题不在 LCM（LCM 只影响显示），而在更早的板级初始化
（bootarg/DRAM/PMIC/DCT 或 preloader 兼容性），表现就是启动即复位。**重建 LK 路线暂停**。

新思路（风险最低，先验证）：**用原机 LK + 正确布局的 64 位 boot.img**。
原机 LK 里本来有完整 K64 路径（`[LK]jump to K64`、`decompress kernel image...`），
之前"64 位不工作"很可能是因为 boot.img 还是 32 位布局（`kernel_addr=0x40008000`）撞上
`while(1)` 对齐检查。而我们现在的 boot.img 是：

- `kernel_addr=0x40080000`（512 KiB 对齐 → 对齐检查直接通过）；
- cmdline `bootopt=64S3,32N2,64N2` —— 原机 LK 的固定偏移解析在 `bootopt=` 后 `0x12`
  处正好是 `"64N2"` 的 `'6'`（`bootopt=64S3,32N2,` 共 18 字符），`strncmp(...,"64",2)` 命中。

所以**原机 LK 很可能可以直接启动我们的 arm64 boot.img**（正常 flash boot 路径）。
验证方式：恢复原机 LK 后 `fastboot flash boot boot.img` → 重启，看 logo/串口/USB ACM。

注意：原机 LK 的 `fastboot boot` 对 64 位镜像不可靠（`cmd_boot()` 不设置全局
`g_boot_hdr`，64 位分支会解引用 NULL），64 位测试请走 **flash boot 正常启动**；
`fastboot boot` 只建议用来验证 32 位原厂镜像。

## 0. 双启动（32/64 自适应，2026-12-17）

原厂 LK 只看 `bootopt` 第三段（`64S3,32N2,64N2` 的 `64N2`）决定 32/64 位；V168 原厂
32 位 `boot.img` 与我们的 arm64 `boot.img` 只有第三段不同，因此同一份 LK 想同时兼容
两种镜像，必须**按内核镜像本身类型**判断。`dual-mode.py`（在 `patches/` 之后由 workflow
调用）做三件事：

1. 在 `app/mt_boot/mt_boot.c` 加 `v168_kernel_is_arm64()`：
   `1f 8b`（gzip，即 `Image.gz`）→ 64 位；偏移 `0x38` 为 `ARM\x64`（裸 arm64 Image）→ 64 位；
   其它（ARM zImage）→ 32 位。
2. `bldr_load_dtb()`（平台初始化时把 `boot.img` 读到 scratch 后）与 `boot_linux_fdt()`
   （真正跳内核前，`fastboot boot` 也走这里）各调一次判定，覆盖 `bootopt` 的结论；
   `V168_FORCE_K64=1` 构建时仍强制 64 位（bring-up 用）。
3. 修 `app/aboot/aboot.c` 的 `cmd_boot()`（`fastboot boot`）：原代码 64 位分支依赖全局
   `g_boot_hdr`，而 `cmd_boot()` 用的是栈上 `hdr`，不设置 → 空指针；补上 `g_boot_hdr`
   和下载缓冲指针。

**32 位路径是保留的**（不是只做 64 位）：判定函数对 ARM zImage 返回 0 →
`g_is_64bit_kernel=0` → `load_image.c` 按原厂逻辑把内核装到 `boot_hdr->kernel_addr`，
`boot_linux_fdt()` 走原厂 32 位分支（+0x2c 取 zImage 大小、dtb 紧随其后、
`entry(0, machtype, tags)`）。默认构建也不带 `V168_FORCE_K64`，不会强开 64 位。
实测产物核对（run `49837012815` 的 `lk_64.bin`）：含
`[V168] kernel payload: %s, boot %s (kernel_size=0x%x)` 判定字符串，
4 字节对齐扫描 `0x41E0xxxx` 指针 0 个、`0x4FF0xxxx` 指针 668 个 → 基址正确。

刷同一个 `lk_64.bin` 后：
- `fastboot flash boot android/boot.img`（原厂 32 位）→ 走原厂 32 位路径；
- `fastboot flash boot boot.img`（arm64）→ 走 64 位路径（含 `kernel_addr` 非 512 KiB
  对齐时的重定位）；
- `fastboot boot <任意 boot.img>` 同样按镜像类型选路径。

## 0.1 无 logo 的原因（2026-12-17 实机反馈）

实机刷入本目录的 `lk_64.bin` 后**没有 logo**，但 fastboot 仍可用 —— 说明 LK 本身在跑，
屏没亮是**显示初始化**的问题：本仓库用通用工程 `bd6737t_65_b_m0` 构建，其
`CUSTOM_LK_LCM="r63417_fhd_dsi_cmd_truly_nt50358"`（FHD 屏），而 V168 原厂 LK 里的面板是
**NT35521**（原厂 LK 字符串：`NT35521 LK id=%d,id2=%d`、`nt35521_dsi_6735_H`，
`[LCM] interface: DSI0`）。LCM 不匹配 → DSI 初始化/背光不成功 → 黑屏。

修复方式：workflow_dispatch 时填 `lk_lcm`（例如 `nt35521_hd720_dsi_vdo_cmi`、
`nt35521_hd720_dsi_vdo_boe`、`nt35521_hd720_dsi_vdo_cmi_tps65132`、`nt35521_hd720_dsi_video_tm`、
`nt35521_hd720_dsi_video_xld`、`nt35521s_hd720_dsi_vdo` 之一），CI 会把
`project/$LK_PROJECT.mk` 的 `CUSTOM_LK_LCM` 改成该值后重建。面板具体是哪个 vendor 变体
未确认，需要逐个试（刷 LK 有风险；优先用 `fastboot boot` 验证内核，LCM 测试再单独刷）。

---

## 1. 为什么原机 LK 引导不了 64 位（代码级原因）

机制（详见 docs 第 2 节）：

```
bootopt=64S3,32N2,64N2
         │    │    └── 内核：AArch64 / Normal / EL2
         │    └─────── LK：AArch32
         └──────────── ATF：AArch64 / EL3
```

- LK 读第三段（`platform_parse_bootopt()`），为 `64` 时置 `g_is_64bit_kernel=1`；
- 64 位路径：`boot_linux_fdt()` 里用 `decompress_kernel()` 把 `Image.gz` 解到 `kernel_addr`，
  然后 `lk_jump64()` → `jumparch64_smc()`，SMC 功能号 `0x82000200`
  （`MTK_SIP_KERNEL_BOOT_AARCH32`），r1=内核入口地址，r4=`KERNEL_64BITS`；
- 之后 LK 就地死等（`Do nothing now! wait for SMC done`），由 ATF 完成 EL3 → EL2 的 AArch64 跳转。

社区源码（`SoCXin/MT6737` 的 `app/mt_boot/mt_boot.c`）里这条路径是**齐全的**，原机 `lk.img`
里也能找到对应字符串（`bootopt=`、`[LK]jump to K64 0x%x`、`64 bit kernel can't boot ...`、
`Do nothing now! wait for SMC done`），说明原机 LK 和这套源码同源。真正卡人的是两个实现缺陷：

1. **第三段用固定偏移解析**：`strncmp(&bootopt_str[i+0x12], "64", 2)`。
   `i+0x12`（= `bootopt=` 8 字节 + `64S3,32N2,` 10 字节）只有在 SMC 段和 LK 段都是
   4 字节形式时才成立；任一段长度变化，第三段就“移位”，`64` 永远匹配不上，内核被静默按 AArch32 启动。
2. **`kernel_addr` 非 512 KiB 对齐 → 死循环**（致命）：
   ```c
   if (g_boot_hdr->kernel_addr & 0x7FFFF) {
       dprintf(CRITICAL,"64 bit kernel can't boot at ...");
       while (1) ;        /* ← 停在这里 */
   }
   ```
   原机 `boot.img` 是 32 位布局：`kernel_addr = 0x40008000`（`kernel_offset 0x8000`），
   不是 512 KiB 对齐。也就是说**只改 bootopt 第三段，必然走到这个 while(1)**，
   表现出来就是“LK 不响应 64 位 bootopt / 不支持 64 位内核”。

   这一点和 docs 里“实验参数未留档、可能把参数错误误判成 LK 不支持”的记录吻合：
   历史上那次失败很可能就是卡在 `0x40008000` 的对齐检查，而不是 ATF 不支持。

我们的补丁把这个死循环改成**自动把解压目标上移到下一个 512 KiB 边界**（`0x40008000 → 0x40080000`），
这样即使 `boot.img` 没有重新打包（仍是 32 位 kernel_offset），`lk_64.bin` 也能把 arm64 内核放到正确地址。
同时把 bootopt 解析改成按逗号分段，并加一个可选强制开关。

## 2. 源码与 commit

| 项 | 值 |
| --- | --- |
| 仓库 | <https://github.com/SoCXin/MT6737> |
| 子目录 | `linux/bootloader/lk`（`platform/mt6735`，同一套 ALPS LK） |
| commit | `89eaf42ad72e6fcde9b1179c7be30e05968fe63c`（2019-11-16，`fix`） |
| 备选仓库 | <https://github.com/lanlanpy/mt6735_bootloader>（同代码，路径在 `bootable/bootloader/lk`，把 `LK_SUBDIR` 换掉即可） |

选择理由：

- 平台是 `platform/mt6735`，和原机 LK 平台代码路径一致；`target/` 下有
  `bd6737t_65_b_m0`、`bd6737t_35_b_m0` 等 MT6737T 配置，`project/*.mk` 与 target 配置齐全；
- 该 commit 是仓库 master 上 `linux/bootloader/lk` 的最后一次改动（2019-03-14 加 bootloader，
  2019-11-16 一次 fix），之后没有更新；**pin 住可以保证补丁上下文稳定、构建可复现**；
- 仓库自带 LK 需要的预编译安全库（`platform/mt6735/lib/libsec.a`、`libauth.a`、`libsplat.a`、
  `libdevinfo.a`，ARM EABI）和 DCT 生成工具（`scripts/dct/DrvGen`），不依赖完整 Android 源码树。

**LK 自身按 AArch32 构建**（`arch/arm`，`ARM_CPU := cortex-a7`），工具链是 32 位
`arm-linux-gnueabi-`；不需要 `aarch64-linux-gnu-`，也不需要动 ATF/TEE（`tee1/tee2.img`）。

## 3. 构建

### 3.1 CI（推荐路径）

`.github/workflows/lk.yml`，`workflow_dispatch` 参数：

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `lk_commit` | 空（用 YAML 里 pin 的 commit） | 只在要复测其它 commit 时填 |
| `lk_project` | `bd6737t_65_b_m0` | V168 是 MT6737T；`65`/`35` 是基带/LCM 配置变体，见「风险」 |
| `force_k64` | `false` | 勾上则编译时加 `V168_FORCE_K64=1`，不依赖 boot.img 的 bootopt 第三段 |
| `release_tag` | 空 | 填了就把产物发到同名 GitHub Release |

流程：装 `gcc-arm-linux-gnueabi` → sparse/blobless 拉 pin 住的 commit（直连失败自动走
`gh-proxy.com`）→ `git apply` 打补丁 → `make` → 校验镜像头/大小/补丁标记 → 上传 artifact
（`lk_64.bin`、`lk_64.bin.sha256`、`build-info.txt`、`build.log`，失败也会上传日志与
`FAILURE-HINT.txt`）。

### 3.2 流水线里做的事（仅说明 CI 行为，**本地禁止执行**）

> 项目硬规则（见仓库根 `README.md`）：内核、LK、initfs 等构建只在 CI/远端进行，
> 本地只做文档/脚本/刷写，**也不在本地跑 qemu**。下面命令只是把 CI 的步骤写清楚，
> 供排查 workflow 时对照，**不要在本机跑**。

```bash
# 1) 取源码（只检出 LK 子目录，排除 Windows/old DCT 以省体积）
git init lk-src && cd lk-src
git remote add origin https://github.com/SoCXin/MT6737
git sparse-checkout init --no-cone
git sparse-checkout set '/linux/bootloader/lk/**' \
  '!/linux/bootloader/lk/scripts/dct/old_dct/**' \
  '!/linux/bootloader/lk/scripts/dct/*.dll' \
  '!/linux/bootloader/lk/scripts/dct/platforms/**'
git fetch --depth 1 --filter=blob:none origin 89eaf42ad72e6fcde9b1179c7be30e05968fe63c
git checkout FETCH_HEAD

# 2) 打补丁（和 CI 完全相同的命令；sparse checkout 下必须从仓库根加 --directory）
for p in /path/to/v168-ci/lk/patches/*.patch; do
  git apply -p1 --directory=linux/bootloader/lk --verbose "$p"
done

# 3) 构建（只构建 lk.bin，跳过 appsboot.mbn，因此不需要 host gcc）
sudo apt-get install -y gcc-arm-linux-gnueabi binutils-arm-linux-gnueabi make
cd linux/bootloader/lk
make bd6737t_65_b_m0 TOOLCHAIN_PREFIX=arm-linux-gnueabi- -j"$(nproc)" \
     build-bd6737t_65_b_m0/lk.bin
# 需要强制 K64 时再加：V168_FORCE_K64=1
```

产物：

- `build-bd6737t_65_b_m0/lk.bin` ← **要刷的镜像**（`scripts/mkimage` 已加 512 B MTK 头，magic `0x58881688`、NAME=`lk`）
- `build-bd6737t_65_b_m0/lk-no-mtk-header.bin`（raw，仅供分析）
- `lk` / `lk.lst` / `lk.sym` / `lk.size`（ELF 与符号表，供核对入口）

### 3.3 构建前提（CI 必须满足）

1. **x86-64 的 runner**：`project/*.mk` 里 `target/<T>/inc` 没有预生成的 DCT 头文件，
   `scripts/drvgen/drvgen.mk` 会调用 `scripts/dct/DrvGen` 生成 `inc/cust_kpd.h`、`cust_eint.h`、
   `cust_gpio_boot.h`、`cust_gpio_usage.h`、`cust_adc.h`、`pmic_drv.[ch]`、`cust_power.h`、
   `cust_clk_buf.h`、`cust_i2c.h`、`cust_eint_md1.h`、mt6735 的 dtsi/pinfunc 等 20+ 个文件。
   - `scripts/dct/DrvGen`：**x86-64 ELF + 仓库自带 Qt5 动态库**（`scripts/dct/lib/*.so`），
     只能跑在 x86-64 上；`ubuntu-24.04` runner 满足。
   - **关键坑（首次 CI 踩过）**：本仓库 `target/*/dct/*/codegen.dws` 是**老的二进制 MDRV 格式**
     （magic `MDRV`，`bldr_load_dtb` 无关，是 DCT 的 Device Working Sheet）。
     新版 `DrvGen` 解析它会报 `cannot parse dws file ...: Encountered incorrectly encoded content`，
     然后**内部回退**执行 `scripts/dct/old_dct/DrvGen`（**i386 静态 ELF**，`ELFCLASS32/EM_386`，
     无 `PT_INTERP`，x86-64 内核靠 IA32 兼容直接执行，不需要装 32 位库）。
     因此 **sparse-checkout 必须保留 `scripts/dct/old_dct/**`**（首次失败就是把它排掉了）。
     workflow 里另外加了两层兜底：CWD 放 `old_dct` 软链；用 `DRVGEN_TOOL` 包装脚本
     （新版失败就直接调 `old_dct/DrvGen`），并把 DrvGen 全量输出写到 `out/drvgen.log`。
   - 若 runner 内核**没有** IA32 兼容（极少数环境，现象是 `Exec format error` / `error no: 8`），
     old_dct 跑不起来，走 §3.5 的预生成头方案。
2. `arm-linux-gnueabi-gcc` / `binutils-arm-linux-gnueabi`（Ubuntu 24.04 = GCC 13）。
3. 仓库自带的预编译安全库（`platform/mt6735/lib/*.a`）——不重编、也不需要 Android 源码树。
4. 只构建 `lk.bin` 目标时**不需要 host gcc**（`appsboot.mbn` 才需要 `mkheader`）；
   若执行不带目标的 `make`，会额外用 host gcc 编 `mkheader` 并生成 `appsboot.mbn`。
5. locale：DrvGen/old dct 对编码敏感，workflow 里统一 `LANG/LC_ALL=C.UTF-8`。
6. 宿主 Ubuntu 的交叉 gcc 默认开栈保护（`-fstack-protector-strong` / `--enable-default-ssp`），
   与 LK「自带 libc、无 libssp」不兼容；已由补丁 0005 在 project mk 里关掉
   （`-fno-stack-protector`）。这是发行版 gcc 默认值问题，不是源码问题。

### 3.4 验证记录

按项目规则（不在本地编译内核/LK，也不跑 qemu，构建一律走 CI）：

- ✅ pin 住的 commit `89eaf42…` 能按 workflow 的 sparse/blobless 方式 fetch + checkout；
- ✅ 五个补丁在 pin 的源码上 `git apply --check` **干净通过**（pristine 逐个 + 0001→0005
  顺序累计都验证过），diffstat：`app/mt_boot/mt_boot.c` +104/−15、两个 `project/*.mk` 各 +35；
- ✅ `.github/workflows/lk.yml` 可被 YAML 解析（本容器没有 python/pyyaml，用 Node 的
  `js-yaml` 解析）；所有 `run:` 步骤逐个过 `bash -n`；
- ❌ **CI #1（run 49729658964, commit 202b568）**：DCT 头生成失败（old_dct 被 sparse 排除，
  `error no: 2`）→ 已按 §3.3 修复；
- ❌→🛠 **CI #2（run 49730942830, commit 72afb62）**：drvgen 成功、**全部 `.o` 编译通过**
  （说明 GCC 13 能编译这份 2017 年代码，只有大量 warning，无 `-Werror`），最后链接
  报 69 行 `multiple definition` → 已加 0004（`-fcommon`）修复；
- ❌→🛠 **CI #3（run 49731717786, commit 1c398fe）**：`multiple definition` 消失；链接报
  `undefined reference to __stack_chk_fail / __stack_chk_guard`（138 / 147 处，全部来自我们
  自己的 `.o`；除这两个符号外**没有**其它 undefined/relocation/error）→ 已加 0005
  （`-fno-stack-protector`）修复。日志里也确认没有 PIE/FORTIFY 相关错误，所以**没有**加
  `-fno-pie`/`-U_FORTIFY_SOURCE` 这类“以防万一”的 flag；
- ⚠️ **仍未验证**：链接能否最终通过、`lk.bin` 真实大小与 mkimage 头部、实机引导。
  下一次 CI 若仍失败，先看 artifact 里的 `drvgen.log` / `build.log`，常见方向：
  链接阶段的其它 `undefined reference`（预编译安全库/符号问题）、`ld.bfd` 参数、镜像超 512 KiB。

### 3.5 备选：预生成 DCT 头（old_dct 不可执行时）

如果 old_dct（i386 静态）在 runner 上也跑不起来（`drvgen.log` 里出现
`Exec format error` / `cannot execute binary file`），不要伪造成功，按下面换方案：

1. 在一台能执行 i386 程序（或 Windows 上用 `scripts/dct/old_dct/DrvGen.exe`）的机器上，
   对 `target/<LK_PROJECT>/dct/dct/codegen.dws` 执行 `scripts/drvgen/drvgen.mk` 里的
   `DrvGen <dws> <out_inc> <out_inc> <type>` 命令，得到 `build-<LK_PROJECT>/inc/` 下的
   20+ 个头文件；
2. 把它们按原相对路径提交到 `lk/prebuilt-headers/<LK_PROJECT>/inc/…`（同名同目录结构，
   内容必须来自**同一个** `codegen.dws`，并在 `lk/prebuilt-headers/README.md` 记录
   dws 的 sha256、DrvGen 版本/来源）；
3. workflow 里 drvgen 步骤改为：先复制 `lk/prebuilt-headers/<LK_PROJECT>/` 到
   `build-<LK_PROJECT>/`，并 `touch` 得比 `codegen.dws` 新，让 `drvgen.mk` 认为已生成
   （它的 `DRVGEN_PREBUILT_CHECK` 也支持直接从 `target/<T>/` 下拷贝现成文件）；
4. 这样构建不再依赖 old_dct，但代价是生成头成为仓库里的“固定输入”，换 project/改 dws
   时必须重新生成。

目前**没有**提交预生成头：先让 CI 用仓库自带的 old_dct 试一次；若确实不行再走这条路。

## 4. 补丁集（`patches/`）

| 补丁 | 文件 | 内容 |
| --- | --- | --- |
| `0001-mt_boot-parse-bootopt-kernel-field.patch` | `app/mt_boot/mt_boot.c` | 把固定偏移 `i+0x12` 的解析改成「按逗号走完 SMC、LK 两段后取第三段」，`64*` → `g_is_64bit_kernel=1`、`32*` → 0；增加 `[V168] bootopt kernel field: AArch64/AArch32` 日志；新增 `V168_FORCE_K64` 编译期强制分支（默认关闭） |
| `0002-mt_boot-relocate-k64-kernel-address.patch` | `app/mt_boot/mt_boot.c` | 64 位分支里，`kernel_addr & 0x7FFFF` 时不再 `while(1)`，而是上移到下一个 512 KiB 边界（`0x40008000 → 0x40080000`）；`decompress_kernel()` 目标与 `entry`（即 SMC 的 x1）都用该地址；加范围提示（`+0x1C00000` 不得超过 LK 基址 `0x41E00000`）；打印 `[V168] K64 entry=0x%08x` |
| `0003-project-add-V168_FORCE_K64-switch.patch` | `project/bd6737t_65_b_m0.mk`、`project/bd6737t_35_b_m0.mk` | `make ... V168_FORCE_K64=1` → `DEFINES += V168_FORCE_K64`，配合 0001 的强制 K64 分支（boot.img cmdline 改不动时的 bring-up 手段） |
| `0004-project-add-fcommon-for-gcc10plus.patch` | `project/bd6737t_65_b_m0.mk`、`project/bd6737t_35_b_m0.mk` | `CFLAGS += -fcommon`：GCC 10+ 默认 `-fno-common`，而 2017 年的 MTK 头文件里直接写变量定义（`mt_gpio.h:12 mutex_t gpio_mutex;`、`mt_mu3d_hal_qmu_drv.h:158-179` 的 `is_bdp`/`rx_bd_list` 等 tentative definition），GCC 13 链接时报 69 行 `multiple definition of ...`。project mk 在 makefile 的 `CFLAGS :=`（第 51 行）之后被 include（第 113 行），其后没有 `CFLAGS :=` 覆盖，所以这里 `+=` 生效 |
| `0005-project-disable-stack-protector.patch` | `project/bd6737t_65_b_m0.mk`、`project/bd6737t_35_b_m0.mk` | `CFLAGS += -fno-stack-protector`：Ubuntu/Debian 的 `gcc-arm-linux-gnueabi` 打包时开了 `--enable-default-ssp`（等价 `-fstack-protector-strong`），而 LK 自带 libc、不链 libssp，链接期报 `undefined reference to __stack_chk_fail / __stack_chk_guard`（CI #3：138 / 147 处，全部来自本工程 `.o`）。LK 自己的 `makefile` 原本只在宿主是 ARM 时才加这个 flag（`ifneq ($(shell uname -m \| grep "arm.*"),)`），x86-64 宿主不生效，故按 target 显式补。该 flag 是代码生成选项，只能放 `CFLAGS`；链接是直接 `$(TOOLCHAIN_PREFIX)ld.bfd $(LDFLAGS)`，塞 LDFLAGS 会 unrecognized option |

补丁用 `git diff` 生成（`-p1`，路径相对 `linux/bootloader/lk`），在 pin 的 commit 上按文件名顺序
0001→0005 验证可干净应用（CI 每次重新拉源码后按这个顺序 `git apply`）。
修改预览：`git apply --stat lk/patches/*.patch`。

`V168_FORCE_K64=1` 的代价：镜像会**无视 bootopt 第三段**，只适合引导 arm64 内核；
拿去引导原机 32 位 Android 内核会失败（要恢复就刷回原机 `lk.img`）。

## 5. 刷写与回滚

> **高风险、且 `fastboot flash lk` 本身还没在本机实测过**：docs/1-lk-boot-64bit.md 已确认
> `fastboot flash boot` 可用（所以 bootshim 路线可回滚），但刷 `lk` 分区是另一回事——刷坏后
> 可能连 fastboot 都进不去。开始前确认 `android/lk.img` 原机备份可用（工作区 `android/` 下已有，
> 512 KiB，sha256 自己先算一份），并保证电量充足。

```bash
# 0) 备份与校验（本机已有 android/lk.img；再确认一次）
sha256sum android/lk.img | tee lk-stock.sha256

# 1) 进 fastboot（关机后 Vol- + Power，或 adb reboot bootloader）
fastboot devices

# 2) 刷入（lk 分区 512 KiB，镜像必须小于它）
correct=$(cut -d' ' -f1 lk_64.bin.sha256); actual=$(sha256sum lk_64.bin | cut -d' ' -f1)
[ "$correct" = "$actual" ] || { echo "sha256 不符，停止"; }

fastboot flash lk lk_64.bin
fastboot reboot
```

- 刷完首次开机的判断：
  - 有 UART：应能看到 `[V168] K64 entry=0x40080000`、`[LK]jump to K64 ...`、
    `Do nothing now! wait for SMC done`，随后是内核日志；
  - 没 UART：看屏幕/`fastboot devices` 是否还能进 LK 的 fastboot（LK 能起来才有）。
- **回滚**（LK 还能进 fastboot 时）：
  ```bash
  fastboot flash lk android/lk.img
  fastboot reboot
  ```
- **回滚不了时**：只能走 MTK 下载模式（SP Flash Tool），需要 preloader 和 DA 文件；
  `android/` 里**没有备份 preloader**，当前不具备这条路 → 这是本方案最大的实操风险。

## 6. 风险与待实机验证

| 风险 | 说明 |
| --- | --- |
| 刷 LK 本身 | 刷坏后可能没有 fastboot；preloader 未备份，MTK 全盘下载模式暂时不可用 |
| **LK 签名 / secure boot** | 原机 `lk.img` 大概率是 MTK 签名/加密过的；我们只能产出**未签名** LK。若 preloader 开了 secure boot 并且强制验签 LK，刷入后会被拒绝启动（表现为刷完重启没反应）。这条路能不能通，第一次实机刷入才知道——**建议先确认本机 secure boot 状态/能否刷回** |
| ATF 是否认这个 SMC | `MTK_SIP_KERNEL_BOOT_AARCH32 (0x82000200)` 由 `tee1/tee2` 的 BL31 实现；若 ATF 版本不支持/参数不符，LK 会停在 `Do nothing now! wait for SMC done`。这层不支持的话，改 LK 也没用，只能走 bootshim（见 §8） |
| project 目标 `65` / `35` | `bd6737t_65_b_m0` / `bd6737t_35_b_m0` 是基带/LCM 配置变体（65 变体多了 `MTK_LCM_DEVICE_TREE_SUPPORT`，35 变体 `MTK_LCM_PHYSICAL_ROTATION=0` 等）。V168 具体对应哪个没有原始工程配置可查，默认 65；若开机黑屏/显示异常，换 35 试（不影响 64 位跳转逻辑） |
| LK 内 LCD/电池/msdc 配置 | 沿用上游 target 配置，可能和 V168 实际 LCM/PMIC 有出入；最坏是黑屏/充电图标异常，不一定影响内核启动 |
| 内核侧参数 | 64 位链路还要求：`bootopt=64S3,32N2,64N2`、arm64 `Image.gz`(+dtb)、`kernel_addr=0x40080000`（512 KiB 对齐；不重打包时靠本 LK 自动上移）、`ramdisk_addr=0x44000000`、`tags_addr=0x4e000000`、page 2048；`0x43000000` 起是 ATF 保留区，不要踩 |
| 32 位回退 | `force_k64` 构建的 LK 不能引导 32 位内核；正常构建仍按 bootopt 第三段决定，32N2 时走原 32 位路径（补丁不改变该分支） |

## 7. 产物与预期大小

- `lk_64.bin`：**未验证**。按原机 `lk.img` 的载荷（MTK 头里 size 字段 `0x4c4a0` ≈ 312,992 B）+
  512 B 头 ≈ 306 KiB，再加补丁新增的日志/代码（<1 KiB），预期 **≈ 306–330 KiB（约 313–338 KB）**；
  `lk` 分区 512 KiB，
  有约 180 KiB 余量。CI 会强制校验 `≤ 512 KiB` 且头部 magic 为 `0x58881688`。
- `lk_64.bin.sha256`、`build-info.txt`（源码 commit、补丁列表+sha256、工具链版本、host、
  构建时间、镜像大小与 sha256）、`build.log`。
- 镜像内自检：CI 断言二进制里存在 `V168` 标记、且**不存在**旧的
  `64 bit kernel can't boot` 字符串（证明 0002 生效）。

## 8. 如果 LK 这条路走不通（替代方案）

- **bootshim**：社区 `mt6735-mainline/bootshim`（<https://github.com/external-mirrors/mt6735-mainline-bootshim>）
  把一段 AArch32 代码放在 `boot.img` 的 kernel 位置，自己发 `0x82000200` SMC 切 AArch64 后
  跳到后接的 arm64 内核/U-Boot，**完全绕过 LK 的 bootopt 逻辑**（只要求 LK 能正常加载并跳到
  `kernel_addr`，也就是原机 32 位 boot 路径）。若本方案卡在「ATF 不支持/验签」或刷 LK 风险太大，
  就回到 docs 第 5 节的 bootshim + 主线内核路线。
- 保留原机 LK 只改 `boot.img`：风险更低（`fastboot flash boot` 已确认可用、可回滚原
  `android/boot.img`），但需要处理 V168 的
  AArch64 目标地址/shim 长度/boot 分区容量，且内核侧工作量不变。

## 0.2.4 CI 修复：`lk_membase` 为空时的 link-base 断言

`lk.yml` 的「整理产物 + 校验」里有一段校验镜像里绝对指针是否落在链接基址窗口的脚本，
原来直接 `int(sys.argv[2], 16)`；把 `lk_membase` 默认值改回空（工程默认 `0x41E00000`）后，
该步骤在空串上抛 `ValueError: invalid literal for int() with base 16: ''`，导致工作流失败
（run `49840823927`）。已修：传入 `${LK_MEMBASE:-0x41E00000}`，并在脚本里再兜底一次。
修复后 run `50062405746` **成功**（`lk_64.bin` 按默认基址 `0x41E00000` 校验通过）。

> 注意：该工作流构建的是我们自己的 LK（`lk_64.bin`），只用于实验；实机 64 位引导走的是
> **原机 `android/lk.img` + 裁剪后的 `boot.img`**（见 `docs/1-lk-boot-64bit.md` 末节）。
