// SPDX-License-Identifier: GPL-2.0
/*
 * v168-keyd - give the V168 front keys something to do.
 *
 * Status quo after the Round 33 key work: the kernel drivers deliver the
 * events (mtk-kpd-mt6735 = the volume rocker on 0x10003000, mtk-pmic-keys =
 * power + the left-side custom key), but a plain Debian/Weston image has no
 * consumer for EV_KEY, so pressing the keys changes nothing at all.  The
 * port's audio stack does not exist yet, so the rocker drives the panel
 * backlight instead: it is visible, useful, and - the reason it exists at all -
 * it doubles as a self-verifying oracle for the key direction.  Watching the
 * screen get brighter or darker tells us which physical switch Linux calls
 * KEY_VOLUMEUP, without having to trust anybody's idea of "the upper key".
 *
 *   volume up   -> brightness +1
 *   volume down -> brightness -1   (never below 1, so the panel stays readable)
 *   custom key  -> run /usr/local/bin/v168-home-action if it exists, else log
 *   power       -> ignored on purpose (logind HandlePowerKey=ignore)
 *
 * The daemon reconnects by itself: /dev/input is re-scanned on a timeout and
 * whenever a device goes away, so it survives module reloads.
 *
 * Deliberately tiny and dependency-free (no libudev, no D-Bus): it is a
 * bring-up tool, and it has to work even when the rest of the system is
 * broken.  Diagnostics go to stderr, i.e. to the journal.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define MAX_DEVS	8
#define BL_ROOT		"/sys/class/backlight"
#define BRIGHT_MIN	1
#define BRIGHT_STEP	1
#define HOME_ACTION	"/usr/local/bin/v168-home-action"

/* The two drivers whose events we consume, by evdev device name. */
static const char *wanted[] = { "mtk-kpd-mt6735", "mtk-pmic-keys" };

struct dev {
	int fd;
	char name[64];
};

static struct dev devs[MAX_DEVS];
static int ndevs;

static void logmsg(const char *fmt, ...)
{
	va_list ap;

	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fputc('\n', stderr);
	fflush(stderr);
}

/* --- backlight ---------------------------------------------------------- */

static char bl_dir[256];
static long bl_max;

static int bl_find(void)
{
	struct dirent *de;
	DIR *d;
	char p[512];
	FILE *f;

	if (bl_dir[0])
		return 0;

	d = opendir(BL_ROOT);
	if (!d)
		return -1;
	while ((de = readdir(d))) {
		if (de->d_name[0] == '.')
			continue;
		snprintf(bl_dir, sizeof(bl_dir), BL_ROOT "/%s", de->d_name);
		break;
	}
	closedir(d);
	if (!bl_dir[0]) {
		logmsg("v168-keyd: no backlight device yet");
		return -1;
	}

	snprintf(p, sizeof(p), "%s/max_brightness", bl_dir);
	f = fopen(p, "r");
	if (!f) {
		bl_dir[0] = '\0';
		return -1;
	}
	if (fscanf(f, "%ld", &bl_max) != 1 || bl_max < 1)
		bl_max = 1;
	fclose(f);
	logmsg("v168-keyd: backlight %s max %ld", bl_dir, bl_max);
	return 0;
}

static long bl_get(void)
{
	char p[512];
	FILE *f;
	long v = -1;

	if (bl_find())
		return -1;
	snprintf(p, sizeof(p), "%s/brightness", bl_dir);
	f = fopen(p, "r");
	if (f) {
		if (fscanf(f, "%ld", &v) != 1)
			v = -1;
		fclose(f);
	}
	return v;
}

static void bl_set(long v)
{
	char p[512], buf[32];
	int fd, n;

	if (bl_find())
		return;
	if (v < BRIGHT_MIN)
		v = BRIGHT_MIN;
	if (v > bl_max)
		v = bl_max;
	snprintf(p, sizeof(p), "%s/brightness", bl_dir);
	fd = open(p, O_WRONLY);
	if (fd < 0) {
		logmsg("v168-keyd: open %s: %s", p, strerror(errno));
		return;
	}
	n = snprintf(buf, sizeof(buf), "%ld", v);
	if (write(fd, buf, n) != n)
		logmsg("v168-keyd: write %s: %s", p, strerror(errno));
	close(fd);
}

static void bl_step(long delta)
{
	long cur = bl_get();

	if (cur < 0)
		return;
	bl_set(cur + (delta > 0 ? BRIGHT_STEP : -BRIGHT_STEP));
	logmsg("v168-keyd: brightness -> %ld/%ld", bl_get(), bl_max);
}

/* --- input devices ----------------------------------------------------- */

static int dev_known(const char *name)
{
	unsigned int i;

	for (i = 0; i < sizeof(wanted) / sizeof(wanted[0]); i++)
		if (!strcmp(name, wanted[i]))
			return 1;
	return 0;
}

static int dev_watched(const char *name)
{
	int i;

	for (i = 0; i < ndevs; i++)
		if (!strcmp(devs[i].name, name))
			return 1;
	return 0;
}

static void dev_scan(void)
{
	struct dirent *de;
	DIR *d;
	char path[256], name[64];

	d = opendir("/dev/input");
	if (!d)
		return;
	while ((de = readdir(d))) {
		int fd;

		if (strncmp(de->d_name, "event", 5))
			continue;
		snprintf(path, sizeof(path), "/dev/input/%s", de->d_name);
		fd = open(path, O_RDONLY | O_NONBLOCK);
		if (fd < 0)
			continue;
		name[0] = '\0';
		if (ioctl(fd, EVIOCGNAME(sizeof(name)), name) < 0 ||
		    !dev_known(name) || dev_watched(name) || ndevs >= MAX_DEVS) {
			close(fd);
			continue;
		}
		devs[ndevs].fd = fd;
		snprintf(devs[ndevs].name, sizeof(devs[ndevs].name), "%s", name);
		logmsg("v168-keyd: watching %s (%s)", path, name);
		ndevs++;
	}
	closedir(d);
}

static void home_action(void)
{
	int rc;

	if (access(HOME_ACTION, X_OK))
		return;
	rc = system(HOME_ACTION " &");
	logmsg("v168-keyd: custom key -> %s (rc=%d)", HOME_ACTION, rc);
}

static void handle(const struct dev *d, const struct input_event *ev)
{
	if (ev->type != EV_KEY || ev->value != 1)
		return;

	switch (ev->code) {
	case KEY_VOLUMEUP:
		logmsg("v168-keyd: %s KEY_VOLUMEUP", d->name);
		bl_step(1);
		break;
	case KEY_VOLUMEDOWN:
		logmsg("v168-keyd: %s KEY_VOLUMEDOWN", d->name);
		bl_step(-1);
		break;
	case KEY_HOME:
		logmsg("v168-keyd: %s KEY_HOME (left-side custom key)", d->name);
		home_action();
		break;
	default:
		break;
	}
}

int main(void)
{
	struct pollfd pfd[MAX_DEVS];
	struct input_event ev;
	int i, ret;
	ssize_t n;

	setvbuf(stderr, NULL, _IOLBF, 0);
	logmsg("v168-keyd: start, built " __DATE__ " " __TIME__);
	bl_find();
	dev_scan();

	for (;;) {
		for (i = 0; i < ndevs; i++) {
			pfd[i].fd = devs[i].fd;
			pfd[i].events = POLLIN;
			pfd[i].revents = 0;
		}
		if (!ndevs) {
			sleep(1);
			bl_find();
			dev_scan();
			continue;
		}

		ret = poll(pfd, ndevs, 2000);
		if (ret < 0) {
			if (errno == EINTR)
				continue;
			logmsg("v168-keyd: poll: %s", strerror(errno));
			sleep(1);
			continue;
		}
		if (ret == 0) {
			dev_scan();	/* cheap, keeps us alive across reloads */
			continue;
		}

		for (i = 0; i < ndevs; i++) {
			if (!pfd[i].revents)
				continue;
			if (pfd[i].revents & (POLLERR | POLLHUP | POLLNVAL)) {
				logmsg("v168-keyd: %s went away", devs[i].name);
				close(devs[i].fd);
				devs[i] = devs[--ndevs];
				i--;
				continue;
			}
			n = read(devs[i].fd, &ev, sizeof(ev));
			if (n == sizeof(ev))
				handle(&devs[i], &ev);
			else if (n < 0 && errno != EAGAIN && errno != EINTR) {
				logmsg("v168-keyd: %s read: %s", devs[i].name,
				       strerror(errno));
				close(devs[i].fd);
				devs[i] = devs[--ndevs];
				i--;
			}
		}

		if (ndevs < (int)(sizeof(wanted) / sizeof(wanted[0])))
			dev_scan();
	}
	return 0;
}
