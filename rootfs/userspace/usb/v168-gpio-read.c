/*
 * v168-gpio-read -- read the raw level of one or more GPIO lines through the
 * GPIO character device ABI (v1), without changing their configuration.
 *
 *   usage: v168-gpio-read <chip> <line> [line...]
 *   e.g.   v168-gpio-read gpiochip0 0 1 2 4
 *
 * Written for Round 93c (micro-USB OTG): the vendor device tree says
 * iddig_gpio = <0x00 0x01> and the vendor pinctrl group is pins = <0x01>, but
 * mainline reads pin 1 high even with an OTG adapter inserted, so we sweep the
 * low GPIOs to find out which pad actually follows the adapter's ID contact.
 *
 * A line that is already claimed by a driver (the pinctrl-based EINT owners,
 * for instance) reports "busy" -- unbind the consumer first if needed.
 *
 * build: aarch64-linux-gnu-gcc -static -O2 -o v168-gpio-read v168-gpio-read.c
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/gpio.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	struct gpiohandle_request req;
	struct gpiohandle_data data;
	char path[128];
	int chip_fd, i, ret;

	if (argc < 3) {
		fprintf(stderr, "usage: %s <chip> <line> [line...]\n", argv[0]);
		return 2;
	}

	if (argv[1][0] == '/')
		snprintf(path, sizeof(path), "%s", argv[1]);
	else
		snprintf(path, sizeof(path), "/dev/%s", argv[1]);

	chip_fd = open(path, O_RDWR);
	if (chip_fd < 0) {
		fprintf(stderr, "open %s: %s\n", path, strerror(errno));
		return 1;
	}

	/* one handle per line: a busy line must not spoil the rest of the sweep */
	for (i = 2; i < argc; i++) {
		int fd, line = atoi(argv[i]);

		memset(&req, 0, sizeof(req));
		req.lineoffsets[0] = line;
		req.flags = GPIOHANDLE_REQUEST_INPUT;
		req.lines = 1;

		ret = ioctl(chip_fd, GPIO_GET_LINEHANDLE_IOCTL, &req);
		if (ret < 0) {
			printf("gpio %-3d: <unavailable: %s>\n", line,
			       errno == EBUSY ? "busy" : strerror(errno));
			continue;
		}
		fd = req.fd;

		memset(&data, 0, sizeof(data));
		ret = ioctl(fd, GPIOHANDLE_GET_LINE_VALUES_IOCTL, &data);
		if (ret < 0)
			printf("gpio %-3d: <read failed: %s>\n", line,
			       strerror(errno));
		else
			printf("gpio %-3d: %d\n", line, data.values[0]);

		close(fd);
	}

	close(chip_fd);
	return 0;
}
