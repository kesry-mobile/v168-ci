/*
 * v168-i2c-reg -- read/write single registers of an I2C device from userspace.
 *
 *   usage: v168-i2c-reg <bus> <addr7> dump [first] [last]
 *          v168-i2c-reg <bus> <addr7> r <reg>
 *          v168-i2c-reg <bus> <addr7> w <reg> <val>
 *
 * Written for Round 93d (micro-USB OTG on the V168): the port's external
 * charger is an NCP1854 at I2C1/0x36 and its CTRL1 bit 5 is OTG_EN, the only
 * plausible 5 V source for a downstream device.  The in-tree
 * ncp1854_charger.c driver does not expose that bit, so this pokes the chip
 * directly (rmmod the driver first if you want no interference).
 *
 * Uses the kernel's I2C_SMBUS ioctl, so no libi2c is needed and the binary can
 * be linked statically.
 *
 * build: aarch64-linux-gnu-gcc -static -O2 -o v168-i2c-reg v168-i2c-reg.c
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/i2c-dev.h>
#include <linux/i2c.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int smbus_access(int fd, char read_write, unsigned char command,
			int size, union i2c_smbus_data *data)
{
	struct i2c_smbus_ioctl_data args = {
		.read_write = read_write,
		.command = command,
		.size = size,
		.data = data,
	};

	return ioctl(fd, I2C_SMBUS, &args);
}

static int reg_read(int fd, unsigned char reg)
{
	union i2c_smbus_data data;
	int ret;

	ret = smbus_access(fd, I2C_SMBUS_READ, reg, I2C_SMBUS_BYTE_DATA, &data);
	if (ret < 0)
		return ret;
	return data.byte;
}

static int reg_write(int fd, unsigned char reg, unsigned char val)
{
	union i2c_smbus_data data;

	data.byte = val;
	return smbus_access(fd, I2C_SMBUS_WRITE, reg, I2C_SMBUS_BYTE_DATA, &data);
}

int main(int argc, char **argv)
{
	int fd, i, v;
	unsigned addr, reg, val, first = 0x00, last = 0x12;
	char path[32];

	if (argc < 4) {
		fprintf(stderr, "usage: %s <bus> <addr7> dump|r|w ...\n", argv[0]);
		return 2;
	}
	addr = strtoul(argv[2], NULL, 0);

	if (argv[1][0] == '/')
		snprintf(path, sizeof(path), "%s", argv[1]);
	else
		snprintf(path, sizeof(path), "/dev/i2c-%s", argv[1]);

	fd = open(path, O_RDWR);
	if (fd < 0) {
		fprintf(stderr, "open %s: %s\n", path, strerror(errno));
		return 1;
	}
	if (ioctl(fd, I2C_SLAVE, addr) < 0) {
		fprintf(stderr, "I2C_SLAVE 0x%02x: %s\n", addr, strerror(errno));
		return 1;
	}

	if (!strcmp(argv[3], "dump")) {
		if (argc > 4)
			first = strtoul(argv[4], NULL, 0);
		if (argc > 5)
			last = strtoul(argv[5], NULL, 0);
		for (i = (int)first; i <= (int)last; i++) {
			v = reg_read(fd, (unsigned char)i);
			if (v < 0)
				printf("reg 0x%02x: <err %s>\n", i, strerror(errno));
			else
				printf("reg 0x%02x = 0x%02x  bits:%s%s%s%s%s%s%s%s\n", i, v,
				       v & 0x80 ? " 7" : "", v & 0x40 ? " 6" : "",
				       v & 0x20 ? " 5" : "", v & 0x10 ? " 4" : "",
				       v & 0x08 ? " 3" : "", v & 0x04 ? " 2" : "",
				       v & 0x02 ? " 1" : "", v & 0x01 ? " 0" : "");
		}
	} else if (!strcmp(argv[3], "r")) {
		reg = strtoul(argv[4], NULL, 0);
		v = reg_read(fd, (unsigned char)reg);
		if (v < 0) {
			fprintf(stderr, "read 0x%02x: %s\n", reg, strerror(errno));
			return 1;
		}
		printf("reg 0x%02x = 0x%02x\n", reg, v);
	} else if (!strcmp(argv[3], "w")) {
		reg = strtoul(argv[4], NULL, 0);
		val = strtoul(argv[5], NULL, 0);
		if (reg_write(fd, (unsigned char)reg, (unsigned char)val) < 0) {
			fprintf(stderr, "write 0x%02x=0x%02x: %s\n", reg, val, strerror(errno));
			return 1;
		}
		printf("wrote reg 0x%02x = 0x%02x\n", reg, val);
	} else {
		fprintf(stderr, "unknown command %s\n", argv[3]);
		return 2;
	}

	close(fd);
	return 0;
}
