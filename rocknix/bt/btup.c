/* V168：对 MTK 核内 HCI 设备（mtk_stp_bt_soc 注册的 hci0）执行 HCIDEVUP/HCIDEVDOWN。
 * 芯片的实际射频上电发生在 hdev->open() 里，也就是 HCIDEVUP 触发的时候。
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
	int dev = argc > 1 ? atoi(argv[1]) : 0;
	int down = (argc > 2 && strcmp(argv[2], "down") == 0);
	int fd = socket(AF_BLUETOOTH, SOCK_RAW, BTPROTO_HCI);
	if (fd < 0) {
		fprintf(stderr, "socket(AF_BLUETOOTH): %s\n", strerror(errno));
		return 1;
	}
	if (ioctl(fd, down ? HCIDEVDOWN : HCIDEVUP, dev) < 0) {
		fprintf(stderr, "hci%d %s: %s\n", dev, down ? "down" : "up", strerror(errno));
		close(fd);
		return 1;
	}
	printf("hci%d %s: ok\n", dev, down ? "down" : "up");
	close(fd);
	return 0;
}
