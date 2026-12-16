#!/usr/bin/env python3
"""给 LK 打「双启动（32/64 位自适应）」补丁（在 lk/patches/*.patch 之后运行）。

背景
----
原厂 LK 靠 boot.img cmdline 里的 bootopt 第三段决定 32/64 位；V168 原厂
boot.img（32 位）和我们的 arm64 boot.img 的 bootopt 前两段一样，第三段
才是 64N2。只信 bootopt 会有两个问题：
  1) 只要 boot.img 的 bootopt 被改动/缺失，就走进错误路径（甚至死循环）；
  2) 32 位和 64 位镜像不能共用同一份 LK。

本脚本改成**按内核镜像真实类型**决定：
  - gzip 头（1f 8b）           → Image.gz，走 64 位路径；
  - arm64 Image 头（"ARM\\x64"）→ 走 64 位路径；
  - 其它（ARM zImage）          → 走原厂 32 位路径。
这样同一份 LK：
  - 刷原厂 32 位 Android boot.img → 照旧 32 位启动；
  - 刷/`fastboot boot` 我们的 arm64 boot.img → 走 64 位（含 relocation）。

另外修 `fastboot boot` 的 64 位路径：原代码 64 位分支依赖全局 g_boot_hdr，
而 fastboot 的 cmd_boot() 用的是栈上的 hdr，不设置 g_boot_hdr → 空指针。
这里在 cmd_boot() 里补上 g_boot_hdr 与下载源指针。

脚本是幂等的：重复运行不会重复插入（用标记字符串检查）。
"""
import sys
import os

MT_BOOT = "app/mt_boot/mt_boot.c"
ABOOT = "app/aboot/aboot.c"

HELPER_MARK = "V168_DUAL_MODE_HELPER"

HELPER = r"""
/* ---------------------------------------------------------------------------
 * [V168] 双启动支持：按内核镜像真实类型决定 32/64 位，而不是只信 bootopt。
 * 标记：V168_DUAL_MODE_HELPER
 * ------------------------------------------------------------------------- */
void *g_v168_bootimg_src;	/* fastboot boot 下载缓冲（boot.img 起始地址） */

static void *v168_bootimg_kernel_src(void)
{
	if (g_boot_hdr == NULL)
		return NULL;
	if (g_v168_bootimg_src != NULL)
		return (void *)((unsigned int)g_v168_bootimg_src + g_boot_hdr->page_size);
	return (void *)((unsigned int)target_get_scratch_address() + g_boot_hdr->page_size);
}

static int v168_kernel_is_arm64(const void *img, unsigned int size)
{
	const unsigned char *p = (const unsigned char *)img;

	if (p == NULL)
		return 0;
	/* gzip：arm64 Image.gz（LK 用 gunzip 解压） */
	if (size >= 2 && p[0] == 0x1f && p[1] == 0x8b)
		return 1;
	/* 未压缩的 arm64 Image：偏移 0x38 是 "ARM\x64" */
	if (size >= 0x3c && p[0x38] == 'A' && p[0x39] == 'R' &&
	    p[0x3a] == 'M' && p[0x3b] == 0x64)
		return 1;
	/* 其它（ARM zImage）当 32 位 */
	return 0;
}

static int v168_detect_kernel_bits(void)
{
	void *src = v168_bootimg_kernel_src();
	unsigned int size = g_boot_hdr ? g_boot_hdr->kernel_size : 0;
	int is64;

	if (src == NULL)
		return g_is_64bit_kernel;
	is64 = v168_kernel_is_arm64(src, size);
	dprintf(CRITICAL, "[V168] kernel payload: %s, boot %s (kernel_size=0x%x)\n",
		is64 ? "gzip/arm64" : "arm32 zImage",
		is64 ? "64-bit" : "32-bit", size);
	return is64;
}

static void v168_update_kernel_bits(void)
{
#ifndef V168_FORCE_K64
	g_is_64bit_kernel = v168_detect_kernel_bits();
#endif
}
/* ------------------------------- [V168] 双启动支持 end ------------------- */
"""


def patch_mt_boot(path):
    s = open(path).read()
    if HELPER_MARK in s:
        print("mt_boot.c: already patched")
        return
    # 先找 g_boot_hdr 定义（helper 里要用它），helper 插在它后面
    anchor = "boot_img_hdr *g_boot_hdr = NULL;"
    assert anchor in s, "找不到 g_boot_hdr 定义"
    s = s.replace(anchor, anchor + "\n" + HELPER, 1)

    # 1) 平台初始化路径：bldr_load_dtb() 把整个 boot.img 读到 scratch 后先判类型
    anchor = """	ret = mboot_recovery_load_raw_part("boot", (void *)scratch_addr, tmp);
	if (ret < 0) {
		return ret;
	}
"""
    assert anchor in s, "找不到 bldr_load_dtb 的整镜像加载点"
    s = s.replace(anchor, anchor + """
	/* [V168] 双启动：用 boot.img 里的内核类型覆盖 bootopt 的判断 */
	g_boot_hdr = (boot_img_hdr *)scratch_addr;
	v168_update_kernel_bits();
""", 1)

    # 2) 真正跳内核前的路径（含 fastboot boot）：再判一次，容错
    anchor = """#ifndef USE_ITS_BOOTIMG
	unsigned int zimage_size;
	unsigned int dtb_addr=0;
	unsigned int dtb_size;

	if (g_is_64bit_kernel) {"""
    assert anchor in s, "找不到 boot_linux_fdt 的 32/64 分支入口"
    s = s.replace(anchor, """#ifndef USE_ITS_BOOTIMG
	unsigned int zimage_size;
	unsigned int dtb_addr=0;
	unsigned int dtb_size;

	/* [V168] 双启动：fastboot boot 也会走到这里，按下载的内核重新判定 */
	v168_update_kernel_bits();

	if (g_is_64bit_kernel) {""", 1)

    open(path, "w").write(s)
    print("mt_boot.c: dual-mode patched")


def patch_aboot(path):
    s = open(path).read()
    if "V168_DUAL_MODE_ABOOT" in s:
        print("aboot.c: already patched")
        return
    anchor = """	memcpy(&hdr, data, sizeof(hdr));

	/* ensure commandline is terminated */
	hdr.cmdline[BOOT_ARGS_SIZE-1] = 0;
"""
    assert anchor in s, "找不到 cmd_boot 的 hdr 拷贝点"
    s = s.replace(anchor, anchor + """
	/* [V168] V168_DUAL_MODE_ABOOT：让 mt_boot 的 64 位分支知道下载下来的
	 * boot.img 头（原代码只认全局 g_boot_hdr，fastboot boot 时会空指针）。
	 */
	{
		extern struct boot_img_hdr *g_boot_hdr;
		extern void *g_v168_bootimg_src;
		g_boot_hdr = &hdr;
		g_v168_bootimg_src = data;
	}
""", 1)
    open(path, "w").write(s)
    print("aboot.c: dual-mode patched")


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else "."
    patch_mt_boot(os.path.join(root, MT_BOOT))
    patch_aboot(os.path.join(root, ABOOT))


if __name__ == "__main__":
    main()
