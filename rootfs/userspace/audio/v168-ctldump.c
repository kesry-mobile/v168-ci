// SPDX-License-Identifier: GPL-2.0
//
// v168-ctldump.c -- dump (and poke) ALSA mixer controls without alsa-lib.
//
// The mainline initramfs of this port has busybox and nothing else, so there
// is no amixer to ask "which controls does this card expose, and do they carry
// a dB scale?".  This tool talks to /dev/snd/controlC<N> with the raw
// SNDRV_CTL_* ioctls and prints, for every element:
//
//     name, index, type, channel count, min..max (in user units),
//     the dB range, the raw TLV (SNDRV_CTL_TLVT_DB_SCALE decoded) and the
//     current values.
//
// With -w NAME V[,V...] it writes values first, so a control can be driven and
// then read back - and the effect on the codec can be checked independently in
// the PMIC register dump
// (/sys/kernel/debug/regmap/10001000.pwrap/registers).
//
//   usage: v168-ctldump [-c N] [-w NAME VALUE[,VALUE...]]
//   build: aarch64-linux-gnu-gcc -static -O2 -I<hdr>/include
//              -o v168-ctldump v168-ctldump.c   (<hdr> = kernel headers_install)

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include <sound/asound.h>

/*
 * include/uapi/sound/tlv.h is not part of "make headers_install", and these
 * two values are frozen ABI, so carry them here.
 */
#ifndef SNDRV_CTL_TLVT_DB_SCALE
#define SNDRV_CTL_TLVT_DB_SCALE		1	/* dB scale */
#endif
#ifndef SNDRV_CTL_TLVT_DB_MINMAX
#define SNDRV_CTL_TLVT_DB_MINMAX	4	/* dB scale with min/max */
#endif

static const char *type_name(unsigned int type)
{
	switch (type) {
	case SNDRV_CTL_ELEM_TYPE_BOOLEAN:	return "BOOLEAN";
	case SNDRV_CTL_ELEM_TYPE_INTEGER:	return "INTEGER";
	case SNDRV_CTL_ELEM_TYPE_ENUMERATED:	return "ENUMERATED";
	case SNDRV_CTL_ELEM_TYPE_BYTES:		return "BYTES";
	case SNDRV_CTL_ELEM_TYPE_IEC958:	return "IEC958";
	case SNDRV_CTL_ELEM_TYPE_INTEGER64:	return "INTEGER64";
	default:				return "?";
	}
}

static int do_info(int fd, struct snd_ctl_elem_id *id,
		   struct snd_ctl_elem_info *info)
{
	memset(info, 0, sizeof(*info));
	info->id = *id;
	if (ioctl(fd, SNDRV_CTL_IOCTL_ELEM_INFO, info) < 0)
		return -errno;
	return 0;
}

/*
 * SNDRV_CTL_IOCTL_TLV_READ fills in numid, length and then the TLV container:
 *	[0] numid  [1] length (bytes, incl. the container header)
 *	[2] TLV type  [3] payload length in bytes  [4..] payload
 * The length the kernel reports back is the size of the whole TLV blob, so the
 * interesting part starts at index 2.  Returns true and the dB scale when the
 * container is a DB_SCALE (min in 0.01 dB, step in 0.01 dB).
 */
static bool show_tlv(int fd, unsigned int numid, int *db_min, int *db_step)
{
	unsigned int buf[1024];
	struct snd_ctl_tlv *tlv = (struct snd_ctl_tlv *)buf;
	unsigned int type, paylen, i;

	memset(buf, 0, sizeof(buf));
	tlv->numid = numid;
	tlv->length = sizeof(buf) - sizeof(*tlv);
	if (ioctl(fd, SNDRV_CTL_IOCTL_TLV_READ, tlv) < 0)
		return false;

	type = buf[2];
	paylen = buf[3];
	if (paylen > sizeof(buf) - 16)
		paylen = sizeof(buf) - 16;

	printf("    TLV type=%u payload=%u data:", type, paylen);
	for (i = 4; i < 4 + paylen / 4; i++)
		printf(" 0x%08x", buf[i]);
	printf("\n");

	/*
	 * DB_SCALE payload: [min, step | mute<<16] - min and step in 0.01 dB,
	 * both 16 bit fields (SNDRV_CTL_TLV_DB_SCALE_ITEM).
	 */
	if (type == SNDRV_CTL_TLVT_DB_SCALE && paylen >= 8) {
		int min = (short)(buf[4] & 0xffff);
		unsigned int step = buf[5] & 0xffff;
		unsigned int mute = !!(buf[5] & 0x10000);

		printf("    -> dB scale: min %d.%02d dB, step %u.%02u dB, "
		       "mute flag %u\n",
		       min / 100, abs(min % 100), step / 100, step % 100, mute);
		if (db_min)
			*db_min = min;
		if (db_step)
			*db_step = (int)step;
		return true;
	}

	if (type == SNDRV_CTL_TLVT_DB_MINMAX && paylen >= 8) {
		int min = (short)(buf[4] & 0xffff);
		int max = (short)(buf[5] & 0xffff);

		printf("    -> dB minmax: %d.%02d .. %d.%02d dB\n",
		       min / 100, abs(min % 100), max / 100, abs(max % 100));
	}

	return false;
}

static void dump_one(int fd, struct snd_ctl_elem_id *id)
{
	struct snd_ctl_elem_info info;
	int db_min = 0, db_step = 0;
	bool have_scale = false;
	int ret = do_info(fd, id, &info);

	printf("%3u  %-40s iface=%u device=%u subdev=%u\n",
	       id->numid, id->name, id->iface, id->device, id->subdevice);
	if (ret < 0) {
		printf("    <no info: %s>\n", strerror(-ret));
		return;
	}

	printf("    type=%s count=%u access=0x%x",
	       type_name(info.type), info.count, info.access);
	if (info.type == SNDRV_CTL_ELEM_TYPE_INTEGER)
		printf(" range=%ld..%ld step=%lu",
		       (long)info.value.integer.min, (long)info.value.integer.max,
		       (unsigned long)info.value.integer.step);
	if (info.type == SNDRV_CTL_ELEM_TYPE_ENUMERATED)
		printf(" items=%u", info.value.enumerated.items);
	printf("\n");

	if (info.type == SNDRV_CTL_ELEM_TYPE_ENUMERATED) {
		unsigned int i;

		for (i = 0; i < info.value.enumerated.items; i++) {
			struct snd_ctl_elem_info tmp;

			if (do_info(fd, id, &tmp))
				continue;
			tmp.value.enumerated.item = i;
			if (ioctl(fd, SNDRV_CTL_IOCTL_ELEM_INFO, &tmp) == 0)
				printf("    item %u = \"%s\"\n", i,
				       tmp.value.enumerated.name);
		}
	}

	if (info.access & SNDRV_CTL_ELEM_ACCESS_TLV_READ)
		have_scale = show_tlv(fd, id->numid, &db_min, &db_step);

	if (info.access & SNDRV_CTL_ELEM_ACCESS_READ) {
		struct snd_ctl_elem_value val;
		unsigned int i;

		memset(&val, 0, sizeof(val));
		val.id = *id;
		if (ioctl(fd, SNDRV_CTL_IOCTL_ELEM_READ, &val) == 0) {
			printf("    value:");
			for (i = 0; i < info.count; i++)
				printf(" %ld", val.value.integer.value[i]);
			printf("\n");
			if (have_scale && info.count) {
				int v = (int)val.value.integer.value[0];
				int db = db_min + db_step * v;

				printf("    -> current: %d.%02d dB\n",
				       db / 100, abs(db % 100));
			}
		}
	}
}

/* Print "name: type=… count=… value: …" for the current value. */
static void show_cur(const char *name, struct snd_ctl_elem_info *info,
		     struct snd_ctl_elem_value *val)
{
	unsigned int i;

	printf("%s: type=%s count=%u value:", name, type_name(info->type),
	       info->count);
	for (i = 0; i < info->count; i++) {
		if (info->type == SNDRV_CTL_ELEM_TYPE_ENUMERATED)
			printf(" %u", val->value.enumerated.item[i]);
		else
			printf(" %ld", val->value.integer.value[i]);
	}
	printf("\n");
}

/* Item name of an enumerated control, or NULL. */
static const char *enum_item_name(int fd, struct snd_ctl_elem_info *info,
				  unsigned int item)
{
	static struct snd_ctl_elem_info tmp;

	if (do_info(fd, &info->id, &tmp))
		return NULL;
	tmp.value.enumerated.item = item;
	if (ioctl(fd, SNDRV_CTL_IOCTL_ELEM_INFO, &tmp) < 0)
		return NULL;
	return (const char *)tmp.value.enumerated.name;
}

/* Index of an enumerated item given its name, or -1. */
static int enum_item_index(int fd, struct snd_ctl_elem_info *info,
			   const char *name)
{
	unsigned int i;

	for (i = 0; i < info->value.enumerated.items; i++) {
		const char *item = enum_item_name(fd, info, i);

		if (item && !strcasecmp(item, name))
			return (int)i;
	}
	return -1;
}

/*
 * -w NAME VALUE[,VALUE...]
 * VALUE is a number, or - for enumerated controls - an item name.
 * One value is applied to every channel.
 */
static int write_one(int fd, const char *name, const char *values)
{
	struct snd_ctl_elem_id id;
	struct snd_ctl_elem_info info;
	struct snd_ctl_elem_value val;
	unsigned int count, i, k;
	char *copy, *tok, *save = NULL;

	memset(&id, 0, sizeof(id));
	id.iface = SNDRV_CTL_ELEM_IFACE_MIXER;
	id.numid = 0;
	strncpy((char *)id.name, name, sizeof(id.name) - 1);
	id.name[sizeof(id.name) - 1] = 0;
	/* numid 0 means "look up by name"; ELEM_INFO accepts that. */
	if (do_info(fd, &id, &info) < 0) {
		fprintf(stderr, "no such control: %s\n", name);
		return 1;
	}
	count = info.count;

	memset(&val, 0, sizeof(val));
	val.id = info.id;
	if (ioctl(fd, SNDRV_CTL_IOCTL_ELEM_READ, &val) < 0) {
		perror("ELEM_READ");
		return 1;
	}
	printf("before  ");
	show_cur(name, &info, &val);

	copy = strdup(values);
	if (!copy)
		return 1;
	i = 0;
	for (tok = strtok_r(copy, ",", &save); tok && i < count;
	     tok = strtok_r(NULL, ",", &save)) {
		printf("  item %u = \"%s\"\n", i, tok);
		if (info.type == SNDRV_CTL_ELEM_TYPE_ENUMERATED) {
			int idx;

			if (isdigit((unsigned char)tok[0]))
				idx = (int)strtol(tok, NULL, 0);
			else
				idx = enum_item_index(fd, &info, tok);
			if (idx < 0 || (unsigned int)idx >= info.value.enumerated.items) {
				fprintf(stderr, "  bad enum item for %s\n", name);
				free(copy);
				return 1;
			}
			val.value.enumerated.item[i++] = (unsigned int)idx;
		} else {
			val.value.integer.value[i++] = strtol(tok, NULL, 0);
		}
	}
	free(copy);
	if (i == 1) {			/* one value -> all channels */
		for (k = 1; k < count; k++) {
			if (info.type == SNDRV_CTL_ELEM_TYPE_ENUMERATED)
				val.value.enumerated.item[k] =
					val.value.enumerated.item[0];
			else
				val.value.integer.value[k] =
					val.value.integer.value[0];
		}
	}

	val.id = info.id;
	if (ioctl(fd, SNDRV_CTL_IOCTL_ELEM_WRITE, &val) < 0) {
		perror("ELEM_WRITE");
		return 1;
	}
	if (ioctl(fd, SNDRV_CTL_IOCTL_ELEM_READ, &val) < 0) {
		perror("ELEM_READ");
		return 1;
	}
	printf("after   ");
	show_cur(name, &info, &val);
	return 0;
}

int main(int argc, char **argv)
{
	struct snd_ctl_card_info ci;
	struct snd_ctl_elem_list list;
	struct snd_ctl_elem_id *ids;
	char path[64];
	const char *write_name = NULL, *write_vals = NULL;
	bool list_all = false, no_dump = false;
	int card = 0, fd, i, ret = 0;

	for (i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "-c") && i + 1 < argc) {
			card = atoi(argv[++i]);
		} else if (!strcmp(argv[i], "-w") && i + 2 < argc) {
			write_name = argv[++i];
			write_vals = argv[++i];
			no_dump = true;
		} else if (!strcmp(argv[i], "-l")) {
			list_all = true;
		} else if (!strcmp(argv[i], "-q")) {
			no_dump = true;
		} else {
			fprintf(stderr, "usage: %s [-c N] [-w NAME VALUE[,VALUE]] "
				"[-l] [-q]\n"
				"  -w writes first (and skips the full element dump)\n"
				"  -l also lists every element, -q only writes\n",
				argv[0]);
			return 2;
		}
	}

	snprintf(path, sizeof(path), "/dev/snd/controlC%d", card);
	fd = open(path, O_RDWR);
	if (fd < 0) {
		fprintf(stderr, "%s: %s\n", path, strerror(errno));
		return 1;
	}

	memset(&ci, 0, sizeof(ci));
	if (ioctl(fd, SNDRV_CTL_IOCTL_CARD_INFO, &ci) < 0) {
		perror("CARD_INFO");
		return 1;
	}
	printf("card %d: id='%s' name='%s' driver='%s' mixername='%s' "
	       "components='%s'\n", card, ci.id, ci.name, ci.driver, ci.mixername,
	       ci.components);

	if (write_name) {
		ret = write_one(fd, write_name, write_vals);
		printf("\n");
	}

	if (no_dump && !list_all) {
		close(fd);
		return ret;
	}

	memset(&list, 0, sizeof(list));
	if (ioctl(fd, SNDRV_CTL_IOCTL_ELEM_LIST, &list) < 0) {
		perror("ELEM_LIST");
		return 1;
	}
	printf("elements: %u\n", list.count);
	if (!list.count)
		return ret;

	ids = calloc(list.count, sizeof(*ids));
	if (!ids)
		return 1;
	list.pids = ids;
	list.space = list.count;
	if (ioctl(fd, SNDRV_CTL_IOCTL_ELEM_LIST, &list) < 0) {
		perror("ELEM_LIST(2)");
		return 1;
	}

	for (i = 0; i < (int)list.used; i++) {
		printf("\n");
		dump_one(fd, &ids[i]);
	}

	close(fd);
	return ret;
}
