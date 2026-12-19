// SPDX-License-Identifier: GPL-2.0
/*
 * v168_fastboot.c - set MT6328 RTC_PDN1 bit13 ("FAST_BOOT" spare bit) so the
 * stock MediaTek LK (MT6737T / Android 6 vendor bootloader) enters its
 * fastboot mode on the next reset instead of booting Android.
 *
 * Reverse-engineered chain (see notes/fastboot-path-from-linux.md):
 *   Android: adb reboot bootloader
 *     -> sys.powerctl="reboot,bootloader"
 *     -> android_reboot(ANDROID_RB_RESTART2, "bootloader")
 *     -> vendor arch_reset(): strcmp(cmd,"bootloader") -> rtc_mark_fast()
 *     -> hal_rtc_set_spare_register(RTC_FAST_BOOT=1) == RTC_PDN1 bit13
 *     -> WDT reset
 *   LK: boot_mode_select() -> Check_RTC_PDN1_bit13()
 *     -> g_boot_mode = FASTBOOT (99), Set_Clr_RTC_PDN1_bit13(false)
 *     -> fastboot_init()
 *
 * The module does exactly the one PMIC write the vendor kernel does, through
 * the mainline pwrap regmap (MT6328 uses the 16-bit pwrap slave regmap).
 * It does NOT reset by itself unless "now=1" is given.
 *
 * Parameters:
 *   dry=1    - only read/print RTC_PDN1 (zero side effects)
 *   now=1    - kernel_restart() after programming the bit
 *   clear=1  - clear the FAST_BOOT bit instead of setting it
 *   normal=1 - clear FAST_BOOT (bit13) AND KPOC (bit14): next reset boots Android
 *              normally.  KPOC is what makes the stock LK enter its
 *              "Kernel Power Off Charging" UI (and then power off) instead.
 *   unlock=1 - also run the LK RTC_PROT unlock sequence (0x586a/0x9136)
 */
#include <linux/module.h>
#include <linux/moduleparam.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/of_platform.h>
#include <linux/regmap.h>
#include <linux/reboot.h>
#include <linux/delay.h>

#define RTC_PDN1_REG	0x402c	/* PMIC address; RTC_BASE(0x4000)+0x2c */
#define RTC_PROT_REG	0x4036	/* RTC_BASE+0x36 (write protect)     */
#define RTC_WRTGR_REG	0x403c	/* RTC_BASE+0x3c: write 1 to commit  */
#define RTC_FAST_BOOT	BIT(13)	/* RTC_PDN1 bit13 "FAST_BOOT"       */
#define RTC_PDN1_KPOC	BIT(14)	/* RTC_PDN1 bit14 "KPOC" (vendor mtk_rtc_hw.h: RTC_PDN1_KPOC) */

static bool dry;
module_param(dry, bool, 0644);
MODULE_PARM_DESC(dry, "Only read/print RTC_PDN1, write nothing");

static bool now;
module_param(now, bool, 0644);
MODULE_PARM_DESC(now, "Reboot immediately after programming the bit");

static bool clear;
module_param(clear, bool, 0644);
MODULE_PARM_DESC(clear, "Clear the FAST_BOOT bit instead of setting it");

static bool unlock;
module_param(unlock, bool, 0644);
MODULE_PARM_DESC(unlock, "Run the RTC_PROT unlock sequence before writing");

static bool normal;
module_param(normal, bool, 0644);
MODULE_PARM_DESC(normal, "Clear FAST_BOOT(bit13) and KPOC(bit14) -> next reset boots Android normally (not fastboot, not the charging UI)");

static int rtc_trigger(struct regmap *map)
{
	int ret = regmap_write(map, RTC_WRTGR_REG, 1);

	if (ret)
		return ret;
	udelay(100);
	return 0;
}

static int rtc_prot_unlock(struct regmap *map)
{
	int ret;

	ret = regmap_write(map, RTC_PROT_REG, 0x586a);
	if (ret)
		return ret;
	ret = rtc_trigger(map);
	if (ret)
		return ret;
	ret = regmap_write(map, RTC_PROT_REG, 0x9136);
	if (ret)
		return ret;
	return rtc_trigger(map);
}

static int rtc_prot_lock(struct regmap *map)
{
	int ret = regmap_write(map, RTC_PROT_REG, 0);

	if (ret)
		return ret;
	return rtc_trigger(map);
}

static int __init v168_fastboot_init(void)
{
	struct device_node *np;
	struct platform_device *pdev;
	struct regmap *map;
	unsigned int v, want;
	int ret;

	/* The PMIC wrapper owns the regmap; all PMIC children share it. */
	np = of_find_compatible_node(NULL, NULL, "mediatek,mt6735-pwrap");
	if (!np) {
		pr_err("v168_fastboot: no pwrap node\n");
		return -ENODEV;
	}
	pdev = of_find_device_by_node(np);
	of_node_put(np);
	if (!pdev) {
		pr_err("v168_fastboot: no pwrap device\n");
		return -ENODEV;
	}
	map = dev_get_regmap(&pdev->dev, NULL);
	if (!map) {
		pr_err("v168_fastboot: no pwrap regmap\n");
		return -ENODEV;
	}

	ret = regmap_read(map, RTC_PDN1_REG, &v);
	if (ret) {
		pr_err("v168_fastboot: read RTC_PDN1 failed: %d\n", ret);
		return ret;
	}
	pr_info("v168_fastboot: RTC_PDN1=0x%04x (FAST_BOOT bit=%u)\n",
		v, !!(v & RTC_FAST_BOOT));

	if (dry)
		return 0;

	if (normal)
		want = v & ~(RTC_FAST_BOOT | RTC_PDN1_KPOC);
	else if (clear)
		want = v & ~RTC_FAST_BOOT;
	else
		want = v | RTC_FAST_BOOT;

	if (unlock) {
		ret = rtc_prot_unlock(map);
		if (ret) {
			pr_err("v168_fastboot: PROT unlock failed: %d\n", ret);
			return ret;
		}
	}

	ret = regmap_write(map, RTC_PDN1_REG, want);
	if (ret) {
		pr_err("v168_fastboot: write RTC_PDN1 failed: %d\n", ret);
		return ret;
	}
	ret = rtc_trigger(map);
	if (ret) {
		pr_err("v168_fastboot: write WRTGR failed: %d\n", ret);
		return ret;
	}

	if (unlock) {
		ret = rtc_prot_lock(map);
		if (ret) {
			pr_err("v168_fastboot: PROT re-lock failed: %d\n", ret);
			return ret;
		}
	}

	ret = regmap_read(map, RTC_PDN1_REG, &v);
	if (ret) {
		pr_err("v168_fastboot: readback failed: %d\n", ret);
		return ret;
	}
	pr_info("v168_fastboot: RTC_PDN1 now=0x%04x (FAST_BOOT=%s KPOC=%s)\n",
		v, (v & RTC_FAST_BOOT) ? "SET" : "clear",
		(v & RTC_PDN1_KPOC) ? "SET" : "clear");
	if ((v & RTC_FAST_BOOT) != (want & RTC_FAST_BOOT))
		pr_warn("v168_fastboot: WARNING: bit did not change - try unlock=1\n");

	if (now) {
		pr_info("v168_fastboot: restarting (mtk_wdt_restart -> WDT_SWRST)\n");
		kernel_restart(NULL);
	}
	return 0;
}

static void __exit v168_fastboot_exit(void)
{
}

module_init(v168_fastboot_init);
module_exit(v168_fastboot_exit);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("v168: arm RTC_PDN1 FAST_BOOT bit for LK fastboot");
MODULE_AUTHOR("oracle");
