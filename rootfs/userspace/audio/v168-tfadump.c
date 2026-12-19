/*
 * v168-tfadump.c - dump/write TFA9890 registers over I2C (for Android armv7)
 *
 * 用途: 在 *安卓* 里读取 NXP TFA9890 智能功放的寄存器，取得"安卓正在播放时"
 *       的真实状态，作为我方 Linux 侧复现的 ground truth。
 *
 * 编译 (VM):  arm-linux-gnueabihf-gcc -static -O2 -o v168-tfadump v168-tfadump.c
 * 推送:       adb push v168-tfadump /data/local/tmp/ && adb shell su -c 'chmod 755 /data/local/tmp/v168-tfadump'
 * 用法:       su -c '/data/local/tmp/v168-tfadump'            # dump 公开寄存器
 *             su -c '/data/local/tmp/v168-tfadump hidden'     # + 隐藏寄存器 (HIDE_KEY 解锁)
 *             su -c '/data/local/tmp/v168-tfadump w 0x09 0x8228'
 *
 * TFA9890 寄存器协议: 8 位寄存器地址 + 16 位大端数值。写 = [reg][hi][lo]；
 * 读 = [reg] + repeated start + [hi][lo]。
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <linux/i2c.h>
#include <linux/i2c-dev.h>

#define TFA_ADDR 0x34
#define HIDE_KEY_REG 0x40
#define HIDE_KEY_VAL 0x5a6b

static int fd = -1;

static int tfa_xfer(uint8_t reg, uint16_t *val, int is_write)
{
	struct i2c_msg msg[2];
	struct i2c_rdwr_ioctl_data d;
	uint8_t w[3], r[2];

	w[0] = reg;
	if (is_write) {
		w[1] = (uint8_t)(*val >> 8);
		w[2] = (uint8_t)(*val & 0xff);
		msg[0].addr = TFA_ADDR; msg[0].flags = 0; msg[0].len = 3; msg[0].buf = w;
		d.msgs = msg; d.nmsgs = 1;
	} else {
		msg[0].addr = TFA_ADDR; msg[0].flags = 0;        msg[0].len = 1; msg[0].buf = w;
		msg[1].addr = TFA_ADDR; msg[1].flags = I2C_M_RD; msg[1].len = 2; msg[1].buf = r;
		d.msgs = msg; d.nmsgs = 2;
	}

	if (ioctl(fd, I2C_RDWR, &d) < 0)
		return -1;
	if (!is_write)
		*val = ((uint16_t)r[0] << 8) | r[1];
	return 0;
}

static void dump_one(uint8_t reg)
{
	uint16_t v = 0;

	if (tfa_xfer(reg, &v, 0) == 0)
		printf("0x%02x = 0x%04x\n", reg, v);
	else
		printf("0x%02x = <err %s>\n", reg, strerror(errno));
}

int main(int argc, char **argv)
{
	const char *dev = "/dev/i2c-2";
	int hidden = 0;

	if (argc >= 2 && strcmp(argv[1], "hidden") == 0)
		hidden = 1;

	fd = open(dev, O_RDWR);
	if (fd < 0) {
		fprintf(stderr, "open %s: %s\n", dev, strerror(errno));
		return 1;
	}

	if (argc >= 4 && strcmp(argv[1], "w") == 0) {
		uint8_t reg = (uint8_t)strtol(argv[2], NULL, 0);
		uint16_t v = (uint16_t)strtol(argv[3], NULL, 0);
		if (tfa_xfer(reg, &v, 1) == 0)
			printf("wrote 0x%02x = 0x%04x\n", reg, v);
		else
			fprintf(stderr, "write 0x%02x: %s\n", reg, strerror(errno));
		close(fd);
		return 0;
	}

	printf("# TFA9890 @ %s (addr 0x%02x)\n", dev, TFA_ADDR);
	for (int reg = 0x00; reg <= 0x0a; reg++)
		dump_one((uint8_t)reg);

	if (hidden) {
		uint16_t key = HIDE_KEY_VAL;
		printf("# hidden registers (HIDE_KEY unlocked)\n");
		if (tfa_xfer(HIDE_KEY_REG, &key, 1) == 0) {
			int list[] = { 0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46,
				       0x47, 0x48, 0x49, 0x4a, 0x59 };
			for (unsigned i = 0; i < sizeof(list) / sizeof(list[0]); i++)
				dump_one((uint8_t)list[i]);
			key = 0x0000;
			tfa_xfer(HIDE_KEY_REG, &key, 1);
		} else {
			fprintf(stderr, "unhide failed\n");
		}
	}

	close(fd);
	return 0;
}
