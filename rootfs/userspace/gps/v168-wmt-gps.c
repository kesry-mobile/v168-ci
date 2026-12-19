// SPDX-License-Identifier: GPL-2.0
/*
 * v168-wmt-gps - ask the ported MTK WMT service layer to power the CONNSYS
 * GNSS block on or off, using the vendor kernel's own test ioctl.
 *
 * The MT6735 keeps WiFi/BT/GPS/FM inside the connectivity subsystem
 * (CONNSYS).  The AP side of that stack ("WMT") already runs on this phone
 * for WiFi and Bluetooth, and it exposes /dev/stpwmt, whose
 * WMT_IOCTL_FUNC_ONOFF_CTRL ioctl calls
 *   mtk_wcn_wmt_func_on(arg & 0xF)   (arg bit31 set)
 *   mtk_wcn_wmt_func_off(arg & 0xF)  (arg bit31 clear)
 * i.e. the same code path the Bluetooth/WiFi drivers use.  Driver type 2 is
 * WMTDRV_TYPE_GPS.  This tool exists so the GNSS block can be exercised
 * before any GNSS driver exists.
 *
 *   usage: v168-wmt-gps on|off [seconds]
 *
 * Prints what it did and returns 0 when the ioctl reported success.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define WMT_IOC_MAGIC		0xa0
#define WMT_IOCTL_FUNC_ONOFF_CTRL	_IOW(WMT_IOC_MAGIC, 6, int)

#define WMTDRV_TYPE_GPS		2

#define WMT_DEV			"/dev/stpwmt"

int main(int argc, char **argv)
{
	const char *what;
	unsigned int arg;
	int fd, ret, i;

	if (argc < 2) {
		fprintf(stderr, "usage: %s on|off [seconds]\n", argv[0]);
		return 2;
	}

	what = argv[1];
	if (!strcmp(what, "on"))
		arg = 0x80000000u | WMTDRV_TYPE_GPS;
	else if (!strcmp(what, "off"))
		arg = WMTDRV_TYPE_GPS;
	else {
		fprintf(stderr, "usage: %s on|off [seconds]\n", argv[0]);
		return 2;
	}

	fd = open(WMT_DEV, O_RDWR);
	if (fd < 0) {
		fprintf(stderr, "open %s: %s\n", WMT_DEV, strerror(errno));
		return 1;
	}

	/* WMT_OPEN waits for the WMT core to finish initialising. */
	printf("ioctl(%s, FUNC_ONOFF_CTRL, 0x%08x) ...\n", WMT_DEV, arg);
	fflush(stdout);
	ret = ioctl(fd, WMT_IOCTL_FUNC_ONOFF_CTRL, arg);
	printf("rc=%d errno=%d (%s) -> GPS %s %s\n", ret, errno, strerror(errno),
	       what, ret ? "FAILED" : "OK");
	fflush(stdout);

	if (argc > 2) {
		i = atoi(argv[2]);
		printf("holding for %d s\n", i);
		fflush(stdout);
		sleep(i);
	}

	close(fd);
	return ret ? 1 : 0;
}
