/*
 * v168-wmt-up: drive the vendor MTK connectivity stack from userspace, the way
 * wmt_loader / 6620_launcher do on the stock firmware.
 *
 *   1. /dev/wmtdetect   : GET_SOC_CHIP_ID, SET_CHIP_ID, DO_MODULE_INIT
 *                         -> mtk_wcn_soc_common_drv_init() -> WMT_init()
 *   2. /dev/stpwmt      : WMT_IOCTL_SET_STP_MODE with STP_BTIF_FULL
 *                         -> wmt_lib_set_hif() -> hifType = WMT_HIF_BTIF,
 *                            STP if-tx = STP_BTIF_IF_TX
 *                         Without this WMT core reports "no hif info!" and
 *                         refuses to power the chip on.
 *   3. /dev/wmtWifi     : write "1" -> mtk_wcn_wmt_func_on(WMTDRV_TYPE_WIFI)
 *                         -> CONSYS power on + firmware download + wlan0
 *
 * MT6735 reaches CONNSYS over BTIF (STP over BTIF), not SDIO.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/ioctl.h>

/* common/common_detect/wmt_detect.h */
#define WMT_DETECT_IOC_MAGIC 'w'
#define COMBO_IOCTL_GET_SOC_CHIP_ID  _IOR(WMT_DETECT_IOC_MAGIC, 3, int)
#define COMBO_IOCTL_SET_CHIP_ID      _IOW(WMT_DETECT_IOC_MAGIC, 1, int)
#define COMBO_IOCTL_DO_MODULE_INIT   _IOR(WMT_DETECT_IOC_MAGIC, 4, int)

/* conn_soc/linux/pri/wmt_dev.c : WMT_IOC_MAGIC 0xa0 */
#define WMT_IOC_MAGIC 0xa0
#define WMT_IOCTL_SET_STP_MODE       _IOW(WMT_IOC_MAGIC, 5, int)
#define WMT_IOCTL_WMT_TELL_CHIPID    _IOW(WMT_IOC_MAGIC, 23, int)
#define WMT_IOCTL_FUNC_ONOFF_CTRL    _IOW(WMT_IOC_MAGIC, 6, int)

/* conn_soc/linux/pri/include/wmt_dev.h + core/include/wmt_core.h */
#define STP_UART_FULL 0x01
#define STP_BTIF_FULL 0x03
#define STP_SDIO      0x04
#define WMT_FM_I2C    1
#define WMT_FM_COMM   2

#define WMTDRV_TYPE_WIFI 3

#define DEFAULT_CHIPID 0x0321u

static int fd_wmtdetect = -1;
static int fd_stpwmt = -1;
static unsigned int chipid = DEFAULT_CHIPID;

static void step(const char *what, long rc)
{
	printf("  %-34s -> %ld  errno=%d (%s)\n", what, rc, errno, strerror(errno));
	errno = 0;
}

int main(int argc, char **argv)
{
	long r;
	int n;
	int need_detect;
	unsigned int stp_arg;
	if (argc > 1)
		chipid = (unsigned int)strtoul(argv[1], NULL, 0);

	/* ---- 1: detect device: chip id + SOC driver init ------------------- */
	/*
	 * Only do this when the WMT core is not up yet: WMT_init() must not be
	 * entered twice (the second call fails to register its chardev and, more
	 * importantly, re-initialises the fifos behind the live core's back,
	 * which leaves /dev/stpwmt returning EIO).
	 */
	need_detect = (access("/dev/stpwmt", F_OK) != 0);
	if (need_detect) {
		fd_wmtdetect = open("/dev/wmtdetect", O_RDWR);
		if (fd_wmtdetect < 0) {
			fprintf(stderr, "open /dev/wmtdetect: %s\n", strerror(errno));
			return 1;
		}
		printf("[1] /dev/wmtdetect: chip id + SOC driver init\n");
		errno = 0;
		r = ioctl(fd_wmtdetect, COMBO_IOCTL_GET_SOC_CHIP_ID, 0);
		step("GET_SOC_CHIP_ID", r);
		if (r > 0)
			chipid = (unsigned int)r;
		printf("    chipid = 0x%04x\n", chipid);

		errno = 0;
		r = ioctl(fd_wmtdetect, COMBO_IOCTL_SET_CHIP_ID, (unsigned long)chipid);
		step("SET_CHIP_ID", r);

		errno = 0;
		r = ioctl(fd_wmtdetect, COMBO_IOCTL_DO_MODULE_INIT, (unsigned long)chipid);
		step("DO_MODULE_INIT (WMT_init)", r);
	} else {
		printf("[1] /dev/stpwmt already present: WMT core is up, skipping detect init\n");
	}

	/* ---- 2: STP transport (BTIF) --------------------------------------- */
	fd_stpwmt = open("/dev/stpwmt", O_RDWR);
	if (fd_stpwmt < 0) {
		fprintf(stderr, "open /dev/stpwmt: %s\n", strerror(errno));
		return 2;
	}
	printf("[2] /dev/stpwmt\n");
	stp_arg = (WMT_FM_COMM << 4) | STP_BTIF_FULL;
	errno = 0;
	r = ioctl(fd_stpwmt, WMT_IOCTL_WMT_TELL_CHIPID, (unsigned long)chipid);
	step("WMT_TELL_CHIPID", r);

	errno = 0;
	r = ioctl(fd_stpwmt, WMT_IOCTL_SET_STP_MODE, (unsigned long)stp_arg);
	printf("    arg FM=%u STP=0x%02x\n", WMT_FM_COMM, STP_BTIF_FULL);
	step("SET_STP_MODE(BTIF,FM_COMM)", r);

	/* ---- 3: WiFi function on -> CONSYS power on + firmware ----------- */
	/*
	 * The vendor driver tears the netdev down on the last close of
	 * /dev/wmtWifi, so this process has to keep the fd open. It stays in
	 * the foreground; stopping it (Ctrl-C, timeout) is what powers WiFi off.
	 */
	printf("[3] /dev/wmtWifi write \"1\" (func_on WIFI)\n");
	n = open("/dev/wmtWifi", O_RDWR);
	if (n < 0) {
		perror("open /dev/wmtWifi");
		return 3;
	}
	errno = 0;
	r = write(n, "1", 1);
	step("write 1", r);
	for (int i = 0; i < 15; i++) {
		sleep(1);
		if (access("/sys/class/net/mt6625_0", F_OK) == 0)
			break;
	}
	system("ip link set mt6625_0 up 2>/dev/null; ls /sys/class/net/");
	printf("holding /dev/wmtWifi open; WiFi stays up until this exits\n");
	for (;;)
		pause();

	if (fd_stpwmt >= 0)
		close(fd_stpwmt);
	if (fd_wmtdetect >= 0)
		close(fd_wmtdetect);
	return 0;
}
