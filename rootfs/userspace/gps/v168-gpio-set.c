/*
 * v168-gpio-set -- hold one GPIO output line at a level through the GPIO
 * character device ABI (v1), for as long as this process runs.
 *
 *   usage: v168-gpio-set <chip> <line> <0|1> [seconds]
 *   e.g.   v168-gpio-set gpiochip0 61 1 600
 *
 * Written for the Round 87 GPS external-LNA experiment: the port never drives
 * GPIO61 (the WMT driver logs "no consys pinctrl, skip gps lna ctrl" because
 * the DT has no gps_lna pinctrl states), so this stands in for the vendor's
 * pinctrl_select_state("gps_lna_state_oh") while we measure.
 *
 * The line only stays asserted while the handle is open, hence the process
 * keeps running until it is killed or the timeout expires.
 *
 * build: aarch64-linux-gnu-gcc -static -O2 -o v168-gpio-set v168-gpio-set.c
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/gpio.h>
#include <stdint.h>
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
	int chip_fd, ret, value, line, seconds = 0;

	if (argc < 4) {
		fprintf(stderr, "usage: %s <chip> <line> <0|1> [seconds]\n", argv[0]);
		return 2;
	}
	line = atoi(argv[2]);
	value = atoi(argv[3]) ? 1 : 0;
	if (argc > 4)
		seconds = atoi(argv[4]);

	if (argv[1][0] == '/')
		snprintf(path, sizeof(path), "%s", argv[1]);
	else
		snprintf(path, sizeof(path), "/dev/%s", argv[1]);

	chip_fd = open(path, O_RDWR);
	if (chip_fd < 0) {
		fprintf(stderr, "open %s: %s\n", path, strerror(errno));
		return 1;
	}

	memset(&req, 0, sizeof(req));
	req.lineoffsets[0] = line;
	req.flags = GPIOHANDLE_REQUEST_OUTPUT;
	req.default_values[0] = value;
	req.lines = 1;

	ret = ioctl(chip_fd, GPIO_GET_LINEHANDLE_IOCTL, &req);
	if (ret < 0) {
		fprintf(stderr, "GPIO_GET_LINEHANDLE(%u): %s\n", line, strerror(errno));
		return 1;
	}

	memset(&data, 0, sizeof(data));
	data.values[0] = value;
	ret = ioctl(req.fd, GPIOHANDLE_SET_LINE_VALUES_IOCTL, &data);
	if (ret < 0) {
		fprintf(stderr, "GPIOHANDLE_SET_LINE_VALUES: %s\n", strerror(errno));
		return 1;
	}

	printf("gpiochip=%s line=%d value=%d held for %s\n", argv[1], line, value,
	       seconds > 0 ? "the requested time" : "as long as this process lives");
	fflush(stdout);
	if (seconds > 0)
		sleep(seconds);
	else
		pause();
	return 0;
}
