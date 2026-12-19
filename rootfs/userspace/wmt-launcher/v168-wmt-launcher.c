/*
 * v168-wmt-launcher.c
 *
 * PORT (V168 / MT6735 "MT6737T", mainline Linux + Debian):
 *
 * MediaTek's connectivity (WMT) design does NOT scan for the firmware patch
 * files in the kernel.  During power-on the kernel sends the command string
 * "srh_patch" ("search patch") to *userspace* over the WMT chardev
 * (/dev/stpwmt) and blocks up to 2000 ms for an answer:
 *
 *   kernel : wmt_core_stp_init() -> mtk_wcn_soc_sw_init()
 *            -> mtk_wcn_soc_patch_info_prepare()
 *            -> wmt_ctrl(WMT_CTRL_PATCH_SEARCH)
 *            -> wmt_ctrl_ul_cmd("srh_patch")
 *                 sets WMT_STAT_CMD + pWmtDev->cCmd = "srh_patch"
 *                 wakes poll(), waits on cmdResp
 *   user   : poll()/read()  -> "srh_patch"
 *            ioctl(WMT_IOCTL_SET_PATCH_NUM)
 *            ioctl(WMT_IOCTL_SET_PATCH_INFO)  x N
 *            write("ok")                    -> wmt_lib_trigger_cmd_signal(0)
 *
 * On Android that userspace side is the vendor daemon 6620_launcher /
 * wmt_loader.  There is no mainline or Debian port of it, which is why
 * power-on failed with:
 *     [WMT-IC][E]mtk_wcn_soc_sw_init(1055):patch info perpare fail(-1)
 *     [WMT-CORE][E]wmt_core_stp_init(705):...sw_init fail:-6
 *
 * This program is a minimal, faithful replacement for just that role.
 * It reproduces what the vendor launcher does for the SOC/CONSYS path
 * (verified against its own log output on MT7623/MT66xx):
 *
 *   patch name pre-fix:ROMv2_lm_patch   fwVersion:0x8a00
 *     /etc/firmware//ROMv2_lm_patch_1_0_hdr.bin
 *       read patch info:0x22,0x00,0x06,0x00   gdwonseq = [2]
 *     /etc/firmware//ROMv2_lm_patch_1_1_hdr.bin
 *       read patch info:0x21,0x00,0x0e,0xf0   gdwonseq = [1]
 *   cmd(srh_patch) resp(ok)
 *
 * i.e.
 *   - scan <fwdir>/ROMv2_lm_patch*_hdr.bin
 *   - vendor 6620_launcher (disasm of the phone binary, and BPI
 *     stp_uart_launcher.c) does lseek(fd, 22) then reads 2 version
 *     bytes and THEN 4 "patch info" bytes. The 4 bytes therefore live
 *     at file offset 24, not 22. On these files that is
 *     1_0 = 22 00 06 00, 1_1 = 21 00 0e f0, which is exactly the
 *     "read patch info" line in every working BPI log.
 *   - download sequence 1..N is the *descending* file name order
 *   - answer "ok"
 *   - download sequence 1..N is the *descending* file name order
 *   - answer "ok"
 *
 * The kernel then loads each file itself (wmt_ctrl_get_patch() ->
 * wmt_dev_patch_get() -> filp_open) and streams it to the chip, so this
 * tool never touches the firmware contents.
 *
 * Build (static aarch64):
 *   aarch64-linux-gnu-gcc -O2 -Wall -static -o wmt-launcher v168-wmt-launcher.c
 */

#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#define WMT_DEV			"/dev/stpwmt"
#define FW_DIR			"/etc/firmware/"
#define PATCH_PREFIX		"ROMv2_lm_patch"
#define PATCH_SUFFIX		"_hdr.bin"
 #define PATCH_ADDR_OFFSET	24
#define PATCH_ADDR_LEN		4
#define MAX_PATCH		8
#define LOG_FILE		"/var/log/v168-wmt-launcher.log"

/* must match drivers/misc/mediatek/connectivity/.../linux/pri/wmt_dev.c */
#define WMT_IOC_MAGIC		0xa0
#define WMT_IOCTL_SET_PATCH_NUM	_IOW(WMT_IOC_MAGIC, 14, int)
#define WMT_IOCTL_SET_PATCH_INFO _IOW(WMT_IOC_MAGIC, 15, char *)

/* must match WMT_PATCH_INFO in .../core/include/wmt_lib.h */
struct wmt_patch_info {
	uint32_t dowloadSeq;
	uint8_t addRess[4];
	uint8_t patchName[256];
};

struct patch {
	char path[512];
	char name[256];
	uint8_t addr[PATCH_ADDR_LEN];
};

static FILE *g_log;
static volatile sig_atomic_t g_stop;

static void logmsg(const char *fmt, ...)
{
	va_list ap;
	char buf[512];
	int n;

	va_start(ap, fmt);
	n = vsnprintf(buf, sizeof(buf), fmt, ap);
	va_end(ap);
	if (n < 0)
		return;

	printf("%s\n", buf);
	fflush(stdout);
	if (g_log) {
		fprintf(g_log, "%s\n", buf);
		fflush(g_log);
	}
}

static void on_signal(int sig)
{
	(void)sig;
	g_stop = 1;
}

static int name_matches(const char *name)
{
	size_t n = strlen(name), p = strlen(PATCH_PREFIX), s = strlen(PATCH_SUFFIX);

	if (n <= p + s)
		return 0;
	return strncmp(name, PATCH_PREFIX, p) == 0 &&
	       strcmp(name + n - s, PATCH_SUFFIX) == 0;
}

/* descending file name order == ascending download sequence (vendor order) */
static int patch_cmp(const void *a, const void *b)
{
	const struct patch *pa = a, *pb = b;

	return -strcmp(pa->name, pb->name);
}

static int read_patch_addr(const char *path, uint8_t *addr)
{
	ssize_t n;
	int fd = open(path, O_RDONLY);

	if (fd < 0)
		return -errno;
	n = pread(fd, addr, PATCH_ADDR_LEN, PATCH_ADDR_OFFSET);
	close(fd);
	if (n != PATCH_ADDR_LEN)
		return -EIO;
	return 0;
}

static int scan_patches(struct patch *patches, int max)
{
	DIR *d = opendir(FW_DIR);
	struct dirent *de;
	int n = 0;

	if (!d) {
		logmsg("ERROR: opendir(%s): %s", FW_DIR, strerror(errno));
		return -1;
	}
	while ((de = readdir(d)) != NULL) {
		if (n >= max) {
			logmsg("WARN: more than %d patch files, ignoring the rest", max);
			break;
		}
		if (!name_matches(de->d_name))
			continue;
		snprintf(patches[n].name, sizeof(patches[n].name), "%s", de->d_name);
		snprintf(patches[n].path, sizeof(patches[n].path), "%s%s", FW_DIR, de->d_name);
		n++;
	}
	closedir(d);

	qsort(patches, n, sizeof(patches[0]), patch_cmp);

	for (int i = 0; i < n; i++) {
		int ret = read_patch_addr(patches[i].path, patches[i].addr);

		if (ret) {
			logmsg("ERROR: cannot read 4-byte patch info at offset %d of %s (%s)",
			       PATCH_ADDR_OFFSET, patches[i].path, strerror(-ret));
			return -1;
		}
	}
	return n;
}

static int serve_srh_patch(int fd)
{
	struct patch patches[MAX_PATCH];
	struct wmt_patch_info info;
	int n, i, ret;

	n = scan_patches(patches, MAX_PATCH);
	if (n <= 0) {
		logmsg("srh_patch: no patch file found in %s (%s*%s)", FW_DIR,
		       PATCH_PREFIX, PATCH_SUFFIX);
		return -1;
	}
	logmsg("srh_patch: %d patch file(s)", n);

	ret = ioctl(fd, WMT_IOCTL_SET_PATCH_NUM, n);
	if (ret < 0) {
		logmsg("ERROR: SET_PATCH_NUM(%d): %s", n, strerror(errno));
		return -1;
	}

	for (i = 0; i < n; i++) {
		memset(&info, 0, sizeof(info));
		info.dowloadSeq = i + 1;	/* 1-based download sequence */
		memcpy(info.addRess, patches[i].addr, PATCH_ADDR_LEN);
		/*
		 * The vendor 6620_launcher splits the first byte into
		 * gPatchNum (high nibble) and gDwonSeq (low nibble), then
		 * forces addRess[0] = 0 before the ioctl. The kernel copies
		 * these 4 bytes straight into the address command, so leaving
		 * 0x21 here makes the ROM reject the address.
		 */
		info.addRess[0] = 0x00;
		snprintf((char *)info.patchName, sizeof(info.patchName), "%s", patches[i].path);

		ret = ioctl(fd, WMT_IOCTL_SET_PATCH_INFO, &info);
		if (ret < 0) {
			logmsg("ERROR: SET_PATCH_INFO(seq %u, %s): %s", info.dowloadSeq,
			       patches[i].path, strerror(errno));
			return -1;
		}
		logmsg("  seq %d: %s  info 0x%02x,0x%02x,0x%02x,0x%02x", info.dowloadSeq,
		       patches[i].path, info.addRess[0], info.addRess[1], info.addRess[2],
		       info.addRess[3]);
	}
	return 0;
}

static int wmt_write(int fd, const char *s)
{
	ssize_t n = write(fd, s, strlen(s));

	if (n < 0) {
		logmsg("ERROR: write(%s): %s", s, strerror(errno));
		return -1;
	}
	return 0;
}

int main(int argc, char **argv)
{
	struct pollfd pfd;
	int fd, verbose = 0, tries;

	for (int i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "-v"))
			verbose = 1;
		else {
			fprintf(stderr, "usage: %s [-v]\n", argv[0]);
			return 2;
		}
	}

	signal(SIGTERM, on_signal);
	signal(SIGINT, on_signal);

	g_log = fopen(LOG_FILE, "a");
	if (g_log)
		setvbuf(g_log, NULL, _IOLBF, 0);

	/*
	 * The WMT chardev only exists once mtk_stp_wmt_soc.ko is loaded.  On
	 * Debian we may well be started before the connectivity module
	 * bring-up, and the kernel only waits ~2 s for our answer to
	 * "srh_patch" - so wait for the device node instead of exiting.
	 */
	for (tries = 0; ; tries++) {
		fd = open(WMT_DEV, O_RDWR);
		if (fd >= 0)
			break;
		if (g_stop)
			return 0;
		if (tries == 0 || !(tries % 10))
			logmsg("waiting for %s: %s", WMT_DEV, strerror(errno));
		sleep(1);
	}
	logmsg("wmt-launcher: started, watching %s (fw dir %s)", WMT_DEV, FW_DIR);

	pfd.fd = fd;
	pfd.events = POLLIN;
	while (!g_stop) {
		char cmd[512];
		ssize_t n;

		pfd.revents = 0;
		if (poll(&pfd, 1, 200) < 0) {
			if (errno == EINTR)
				continue;
			logmsg("ERROR: poll: %s", strerror(errno));
			break;
		}
		/* read regardless of POLLIN: also covers a missed wakeup */
		memset(cmd, 0, sizeof(cmd));
		n = read(fd, cmd, sizeof(cmd) - 1);
		if (n < 0) {
			if (errno == EINTR || errno == EAGAIN)
				continue;
			logmsg("ERROR: read: %s", strerror(errno));
			break;
		}
		if (n == 0)
			continue;

		if (verbose)
			logmsg("cmd(%s)", cmd);

		if (!strcmp(cmd, "srh_patch")) {
			if (serve_srh_patch(fd) == 0)
				wmt_write(fd, "ok");
			else
				wmt_write(fd, "-1");
		} else {
			/* only "srh_patch" is issued on the SOC/BTIF path
			 * (the "baud_%d_%d" command is UART-only) */
			logmsg("WARN: unhandled command from kernel: '%s'", cmd);
			wmt_write(fd, "-1");
		}
	}

	logmsg("wmt-launcher: exiting");
	if (g_log)
		fclose(g_log);
	close(fd);
	return 0;
}
