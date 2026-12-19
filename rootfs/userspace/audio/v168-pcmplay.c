// SPDX-License-Identifier: GPL-2.0
//
// v168-pcmplay.c -- play a test tone through a raw ALSA PCM device, with no
// alsa-lib.  The mainline initramfs of this port has busybox and nothing else,
// so this is how a playback path gets exercised on the phone.
//
// It fills the hw_params by hand (masks + intervals, the way alsa-lib's
// snd_pcm_hw_params_any()/snd_pcm_hw_params() pair does), then writes periods
// of a sine wave with SNDRV_PCM_IOCTL_WRITEI_FRAMES, starts the stream and
// prints the status (state, hw_ptr, avail) every second: a hw_ptr that keeps
// moving is proof that the AFE DMA ring is really running.
//
//   usage: v168-pcmplay [-D card] [-d device] [-r rate] [-c channels]
//                       [-p period_frames] [-n periods] [-s seconds]
//                       [-a amplitude_pct] [-f freq] [-F raw_file] [-q]
//   default: card 0 device 0, 44100 Hz, 16 bit stereo, 1024-frame periods,
//            4 periods, 8 s, 4 % amplitude, 440 Hz, sine.
//
//   build: aarch64-linux-gnu-gcc -static -O2 -I<hdr>/include -lm
//              -o v168-pcmplay v168-pcmplay.c   (<hdr> = headers_install)

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#include <sound/asound.h>

static const char *state_name(int state)
{
	switch (state) {
	case SNDRV_PCM_STATE_OPEN:		return "OPEN";
	case SNDRV_PCM_STATE_SETUP:		return "SETUP";
	case SNDRV_PCM_STATE_PREPARED:		return "PREPARED";
	case SNDRV_PCM_STATE_RUNNING:		return "RUNNING";
	case SNDRV_PCM_STATE_XRUN:		return "XRUN";
	case SNDRV_PCM_STATE_DRAINING:		return "DRAINING";
	case SNDRV_PCM_STATE_PAUSED:		return "PAUSED";
	case SNDRV_PCM_STATE_SUSPENDED:		return "SUSPENDED";
	case SNDRV_PCM_STATE_DISCONNECTED:	return "DISCONNECTED";
	default:				return "?";
	}
}

/* param -> slot helpers (see alsa-lib: masks[]/intervals[] are per type).
 * Small single-threaded tool, so the accessors work off one bound pointer.
 */
static struct snd_pcm_hw_params *gp;

#define MSK(par) (&gp->masks[(par) - SNDRV_PCM_HW_PARAM_FIRST_MASK])
#define IVL(par) (&gp->intervals[(par) - SNDRV_PCM_HW_PARAM_FIRST_INTERVAL])

static void interval_fix(struct snd_pcm_hw_params *p, int param, unsigned int v)
{
	gp = p;
	IVL(param)->min = v;
	IVL(param)->max = v;
	IVL(param)->integer = 1;
	IVL(param)->empty = 0;
	IVL(param)->openmin = 0;
	IVL(param)->openmax = 0;
}

static int show_hw_params(struct snd_pcm_hw_params *p)
{
	gp = p;
	printf("  access=%u format=%u channels=%u..%u rate=%u..%u\n",
	       __builtin_ctz(MSK(SNDRV_PCM_HW_PARAM_ACCESS)->bits[0]),
	       __builtin_ctz(MSK(SNDRV_PCM_HW_PARAM_FORMAT)->bits[0]),
	       IVL(SNDRV_PCM_HW_PARAM_CHANNELS)->min,
	       IVL(SNDRV_PCM_HW_PARAM_CHANNELS)->max,
	       IVL(SNDRV_PCM_HW_PARAM_RATE)->min,
	       IVL(SNDRV_PCM_HW_PARAM_RATE)->max);
	printf("  period_size=%u..%u periods=%u..%u buffer_size=%u..%u\n",
	       IVL(SNDRV_PCM_HW_PARAM_PERIOD_SIZE)->min,
	       IVL(SNDRV_PCM_HW_PARAM_PERIOD_SIZE)->max,
	       IVL(SNDRV_PCM_HW_PARAM_PERIODS)->min,
	       IVL(SNDRV_PCM_HW_PARAM_PERIODS)->max,
	       IVL(SNDRV_PCM_HW_PARAM_BUFFER_SIZE)->min,
	       IVL(SNDRV_PCM_HW_PARAM_BUFFER_SIZE)->max);
	printf("  rate_num/den=%u/%u msbits=%u fifo_size=%lu\n",
	       gp->rate_num, gp->rate_den, gp->msbits,
	       (unsigned long)gp->fifo_size);
	return 0;
}

int main(int argc, char **argv)
{
	struct snd_pcm_hw_params params;
	struct snd_pcm_info info;
	struct snd_pcm_status status;
	struct snd_xferi xfer;
	unsigned char *buf;
	char path[64];
	const char *file = NULL;
	int card = 0, device = 0, i, fd, rc;
	unsigned int rate = 44100, channels = 2, period = 1024, periods = 4;
	unsigned int seconds = 8, amp_pct = 4, freq = 440;
	bool quiet = false, use_file = false, paced = false;
	size_t frame_bytes, period_bytes;
	unsigned long long frames_written = 0, frames_total;

	for (i = 1; i < argc; i++) {
		const char *a = argv[i];

		if (!strcmp(a, "-D") && i + 1 < argc)		card = atoi(argv[++i]);
		else if (!strcmp(a, "-d") && i + 1 < argc)	device = atoi(argv[++i]);
		else if (!strcmp(a, "-r") && i + 1 < argc)	rate = atoi(argv[++i]);
		else if (!strcmp(a, "-c") && i + 1 < argc)	channels = atoi(argv[++i]);
		else if (!strcmp(a, "-p") && i + 1 < argc)	period = atoi(argv[++i]);
		else if (!strcmp(a, "-n") && i + 1 < argc)	periods = atoi(argv[++i]);
		else if (!strcmp(a, "-s") && i + 1 < argc)	seconds = atoi(argv[++i]);
		else if (!strcmp(a, "-a") && i + 1 < argc)	amp_pct = atoi(argv[++i]);
		else if (!strcmp(a, "-f") && i + 1 < argc)	freq = atoi(argv[++i]);
		else if (!strcmp(a, "-F") && i + 1 < argc) { file = argv[++i]; use_file = true; }
		else if (!strcmp(a, "-q"))			quiet = true;
		else if (!strcmp(a, "-t"))			paced = true;
		else {
			fprintf(stderr, "bad argument: %s\n", a);
			return 2;
		}
	}

	snprintf(path, sizeof(path), "/dev/snd/pcmC%dD%dp", card, device);
	fd = open(path, O_RDWR);
	if (fd < 0) {
		fprintf(stderr, "%s: %s\n", path, strerror(errno));
		return 1;
	}

	memset(&info, 0, sizeof(info));
	if (ioctl(fd, SNDRV_PCM_IOCTL_INFO, &info) == 0)
		printf("device: %s / %s (%s)\n", info.id, info.name, path);
	else
		printf("device: %s\n", path);

	/* --- hw_params: start from "anything", then pin what we want ------- */
	memset(&params, 0, sizeof(params));
	gp = &params;
	memset(&params.masks, 0xff, sizeof(params.masks));
	for (i = 0; i < (int)(sizeof(params.intervals) / sizeof(params.intervals[0])); i++) {
		params.intervals[i].min = 0;
		params.intervals[i].max = UINT_MAX;
	}
	params.rmask = ~0U;
	if (ioctl(fd, SNDRV_PCM_IOCTL_HW_REFINE, &params) < 0) {
		perror("HW_REFINE");
		return 1;
	}

	MSK(SNDRV_PCM_HW_PARAM_ACCESS)->bits[0] = 1u << SNDRV_PCM_ACCESS_RW_INTERLEAVED;
	MSK(SNDRV_PCM_HW_PARAM_FORMAT)->bits[0] = 1u << SNDRV_PCM_FORMAT_S16_LE;
	MSK(SNDRV_PCM_HW_PARAM_SUBFORMAT)->bits[0] = 1u << SNDRV_PCM_SUBFORMAT_STD;
	interval_fix(&params, SNDRV_PCM_HW_PARAM_SAMPLE_BITS, 16);
	interval_fix(&params, SNDRV_PCM_HW_PARAM_CHANNELS, channels);
	interval_fix(&params, SNDRV_PCM_HW_PARAM_RATE, rate);
	interval_fix(&params, SNDRV_PCM_HW_PARAM_PERIOD_SIZE, period);
	interval_fix(&params, SNDRV_PCM_HW_PARAM_PERIODS, periods);
	params.rmask = ~0U;
	if (ioctl(fd, SNDRV_PCM_IOCTL_HW_PARAMS, &params) < 0) {
		perror("HW_PARAMS");
		return 1;
	}
	printf("hw_params:\n");
	show_hw_params(&params);

	period = IVL(SNDRV_PCM_HW_PARAM_PERIOD_SIZE)->min;
	periods = IVL(SNDRV_PCM_HW_PARAM_PERIODS)->min;
	channels = IVL(SNDRV_PCM_HW_PARAM_CHANNELS)->min;
	rate = IVL(SNDRV_PCM_HW_PARAM_RATE)->min;
	frame_bytes = channels * 2;
	period_bytes = period * frame_bytes;
	if (!period || period > (1u << 20)) {
		fprintf(stderr, "bogus period size %u\n", period);
		return 1;
	}

	// Silence the "unused" warnings for values we only print.
	(void)freq;

	if (ioctl(fd, SNDRV_PCM_IOCTL_PREPARE) < 0) {
		perror("PREPARE");
		return 1;
	}

	buf = malloc(period_bytes);
	if (!buf)
		return 1;
	{
		int in = -1;

		if (use_file) {
			in = open(file, O_RDONLY);
			if (in < 0) {
				fprintf(stderr, "%s: %s\n", file, strerror(errno));
				return 1;
			}
		}
		frames_total = (unsigned long long)rate * seconds;
		while (frames_written < frames_total) {
			unsigned int f, c;

			if (in >= 0) {
				ssize_t got = read(in, buf, period_bytes);

				if (got <= 0)
					break;
				if ((size_t)got < period_bytes)
					memset(buf + got, 0, period_bytes - got);
			} else {
				for (f = 0; f < period; f++) {
					double t = (double)(frames_written + f) / rate;
					int v = (int)(32767.0 * (amp_pct / 100.0) *
						      sin(2.0 * M_PI * freq * t));

					for (c = 0; c < channels; c++) {
						short s = (short)v;
						unsigned char *q = buf +
							(f * channels + c) * 2;

						q[0] = s & 0xff;
						q[1] = (s >> 8) & 0xff;
					}
				}
			}

			xfer.buf = buf;
			xfer.frames = period;
			rc = ioctl(fd, SNDRV_PCM_IOCTL_WRITEI_FRAMES, &xfer);
			if (rc < 0) {
				fprintf(stderr, "WRITEI_FRAMES: %s\n", strerror(errno));
				break;
			}
			if ((unsigned)xfer.result != period) {
				printf("  short write: %ld of %u frames\n",
				       (long)xfer.result, period);
				frames_written += xfer.result;
			} else {
				frames_written += period;
			}

			/* -t: behave like a real-time producer, so a DMA that
			 * runs at the wrong rate shows up as XRUN instead of
			 * silently swallowing the buffer at 8x speed.
			 */
			if (paced)
				usleep((useconds_t)((double)period * 1e6 / rate));
			if (frames_written >= (unsigned long long)4 * period) {
				if (ioctl(fd, SNDRV_PCM_IOCTL_START) < 0 && errno != EBADFD)
					perror("START");
			}
		}
		if (in >= 0)
			close(in);
	}

	/* keep the stream fed until the requested time has passed, printing
	 * the status once per second (state + hw_ptr prove the DMA moves)
	 */
	{
		unsigned int left = seconds;
		snd_pcm_uframes_t last_hw = 0;

		while (left--) {
			sleep(1);
			memset(&status, 0, sizeof(status));
			if (ioctl(fd, SNDRV_PCM_IOCTL_STATUS, &status) < 0) {
				perror("STATUS");
				break;
			}
			if (!quiet)
				printf("  t=%2u s state=%s hw_ptr=%lu appl_ptr=%lu "
				       "avail=%lu (%+ld since last)\n",
				       seconds - left, state_name(status.state),
				       (unsigned long)status.hw_ptr,
				       (unsigned long)status.appl_ptr,
				       (unsigned long)status.avail,
				       (long)(status.hw_ptr - last_hw));
			last_hw = status.hw_ptr;
		}
	}

	printf("frames written: %llu (%.2f s at %u Hz)\n", frames_written,
	       (double)frames_written / rate, rate);
	if (ioctl(fd, SNDRV_PCM_IOCTL_DROP) < 0)
		perror("DROP");
	free(buf);
	close(fd);
	return 0;
}
