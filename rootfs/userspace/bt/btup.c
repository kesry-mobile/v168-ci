/*
 * btup - bring a Linux HCI device up/down without BlueZ.
 *
 * The MTK in-kernel HCI bridge (mtk_stp_bt_soc.ko) powers the BT core on in
 * hdev->open(), which the BT stack only calls when userspace does HCIDEVUP.
 * BlueZ normally does that, but for a first bring-up test a 20-line ioctl tool
 * is enough and keeps the WMT BT power-on path testable on its own.
 *
 *   btup [dev] [down]
 */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

#ifndef AF_BLUETOOTH
#define AF_BLUETOOTH 31
#endif

#define BTPROTO_HCI 1
#define HCIDEVUP _IOW('H', 201, int)
#define HCIDEVDOWN _IOW('H', 202, int)

int main(int argc, char **argv)
{
	int dev = 0;
	int down = 0;
	int fd;
	int ret;

	if (argc > 1)
		dev = atoi(argv[1]);
	if (argc > 2 && !strcmp(argv[2], "down"))
		down = 1;

	fd = socket(AF_BLUETOOTH, SOCK_RAW, BTPROTO_HCI);
	if (fd < 0) {
		fprintf(stderr, "socket(AF_BLUETOOTH): %s\n", strerror(errno));
		return 1;
	}

	ret = ioctl(fd, down ? HCIDEVDOWN : HCIDEVUP, dev);
	if (ret < 0) {
		fprintf(stderr, "hci%d %s: %s\n", dev, down ? "down" : "up",
			strerror(errno));
		close(fd);
		return 1;
	}

	printf("hci%d %s: ok\n", dev, down ? "down" : "up");
	close(fd);
	return 0;
}
