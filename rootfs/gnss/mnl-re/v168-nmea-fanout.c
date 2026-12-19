/*
 * v168-nmea-fanout -- publish the NMEA that `mnld-lite proxy` writes to stdout
 * to GeoClue (a Unix stream socket) and to gpsd (a pty), without loading the
 * MTK library into this process.
 *
 * Why this exists (Round 90, see notes/round90-gnss-bringup-race.md sec.10)
 * -------------------------------------------------------------------------
 * The daemon used to publish from inside the MTK library's own output callback
 * (`mnld-lite serve`).  A core dump showed the library's internal "publish a
 * text message" path calling a NULL function pointer out of an uninitialised
 * heap context (pc=0, message "BEE init ok" in r0, the callback table we
 * register fully populated in the same process) -- so as soon as the library
 * had *any* message to emit, the daemon died with SIGSEGV.
 *
 * The proxy mode never showed that problem, so the two jobs are split:
 *
 *      mnld-lite-proxy proxy <secs> 0xfe | v168-nmea-fanout <socket> <tty>
 *
 * Driving the DSP (and its fragile library) stays in the process that is known
 * to be stable; publishing is plain byte plumbing with no library involvement.
 *
 * The publishing itself is literally the same helper block the daemon used, so
 * the socket/pty semantics verified in Round 89 (permissions, groups, ZDA
 * synthesis, non-blocking clients that get dropped rather than stalling the
 * receiver) are unchanged.
 *
 * Build: tools/mnl-re/build-nmea-fanout.sh  (static: no libc/loader concerns)
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

/*
 * The shared helper block was written inside the patched mnld-lite.c, so it
 * expects that program's types and globals.  Provide the same names here.
 */
typedef unsigned int UINT32;

static UINT32 g_nmea_bytes;
static UINT32 g_nmea_lines;
static unsigned g_fix_ready;
static int g_mnl_start;
static int serve_on;
static char g_workdir[256] = "/var/lib/v168-gps";

static double now_s(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static int open_pty(char *slave, size_t slave_len)
{
	int master;
	char *name;

	master = posix_openpt(O_RDWR | O_NOCTTY);
	if (master < 0)
		return -1;
	if (grantpt(master) || unlockpt(master)) {
		close(master);
		return -1;
	}
	name = ptsname(master);
	if (!name) {
		close(master);
		return -1;
	}
	snprintf(slave, slave_len, "%s", name);
	return master;
}

/* one source of truth: the exact block the daemon used for publishing */
#include "mnld-lite-serve-helpers.c"

static void fanout_usage(const char *argv0)
{
	fprintf(stderr, "usage: %s [<socket>] [<tty>]\n"
		"  reads NMEA on stdin and publishes it (defaults: %s %s)\n",
		argv0, DEFAULT_SERVE_SOCK, "/dev/ttyGNSS0");
}

/*
 * The proxy's stdout is not a clean NMEA stream: the library prints its own
 * chatter there ("NMEA BEE init ok", "EVENT 0 FIX_READY", ...) and the drained
 * NMEA pty is labelled "NMEA-PORT $GNGGA,...".  Publish only real sentences,
 * prefix stripped and CRLF-terminated, because GeoClue and gpsd both have to
 * see a stream that looks like a receiver.
 */
static int fanout_filter(const char *in, size_t inlen, char *out, size_t outsz,
			 size_t *outlen)
{
	const char *p = in, *sent;
	size_t n = inlen, k;

	while (n && (p[n - 1] == '\n' || p[n - 1] == '\r'))
		n--;

	/*
	 * Do not trust the labelling at all: the proxy writes the sentence and its
	 * "NMEA-PORT " tag into the same line (the tag can even trail the sentence's
	 * CR), so scan for a sentence instead of parsing prefixes.  A sentence runs
	 * from '$' to CR/LF, which is exactly what gpsd and GeoClue expect.
	 */
	sent = memchr(p, '$', n);
	if (!sent)
		return 0;
	for (k = 0; sent + k < p + n; k++) {
		if (sent[k] == '\r' || sent[k] == '\n')
			break;
	}
	if (k < 6 || k + 2 > outsz)
		return 0;

	/* GGA field 7 is the fix quality: 0 = no fix.  Worth logging, it is what
	 * this whole round was about. */
	if ((k > 7 && !memcmp(sent, "$GNGGA,", 7)) ||
	    (k > 7 && !memcmp(sent, "$GPGGA,", 7))) {
		size_t i = 0;
		int c = 0;

		while (i < k && c < 6) {
			if (sent[i] == ',')
				c++;
			i++;
		}
		if (c == 6 && i < k && sent[i] != '0')
			g_fix_ready = 1;
	}

	memcpy(out, sent, k);
	out[k] = '\r';
	out[k + 1] = '\n';
	*outlen = k + 2;
	return 1;
}

/*
 * Is this a sentence a receiver emits to describe a session, rather than one of
 * the library's own notes (it adds "$GNACCURACY" and friends even when it has
 * nothing to report)?  Only real receiver traffic may promote a session's state,
 * so a session that produced nothing but "still no fix" can never be treated as
 * good.
 */
static int fanout_is_receiver_nmea(const char *s, size_t len)
{
	static const char *const types[] = { "GGA", "RMC", "GSA", "GSV",
					     "VTG", "GLL", "GNS" };
	size_t i;

	if (len < 7 || s[0] != '$')
		return 0;
	for (i = 0; i < sizeof(types) / sizeof(types[0]); i++) {
		if (!memcmp(s + 3, types[i], 3))
			return 1;
	}
	return 0;
}

/*
 * State promotion (Round 91).  The wrapper only adopts this session's workdir as
 * the next known-good state if the session really got NMEA out, and the only
 * process that knows that is this one.  Touch the marker with the first
 * published sentence, so a session that crashed or never reached the receiver is
 * never promoted, and a crashed session cannot poison the next start.
 */
static void fanout_mark_started(void)
{
	static int done;
	const char *path = getenv("V168_STARTED_MARKER");
	int fd;

	if (done || !path || !*path)
		return;
	fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	if (fd >= 0) {
		close(fd);
		done = 1;
		fprintf(stderr, "gnssd: first receiver sentence, marked %s\n", path);
		fflush(stderr);
	}
}

int main(int argc, char **argv)
{
	const char *sock = argc > 1 ? argv[1] : DEFAULT_SERVE_SOCK;
	const char *tty = argc > 2 ? argv[2] : "/dev/ttyGNSS0";
	char pending[4096], sentence[4200];
	size_t plen = 0, slen;
	unsigned char rbuf[8192];

	if (argc > 1 && (!strcmp(argv[1], "-h") || !strcmp(argv[1], "--help"))) {
		fanout_usage(argv[0]);
		return 0;
	}
	if (argc > 3) {
		fanout_usage(argv[0]);
		return 2;
	}

	signal(SIGPIPE, SIG_IGN);
	signal(SIGTERM, serve_stop);
	signal(SIGINT, serve_stop);

	if (getenv("MNL_WORKDIR"))
		snprintf(g_workdir, sizeof(g_workdir), "%s", getenv("MNL_WORKDIR"));

	snprintf(serve_sock_path, sizeof(serve_sock_path), "%s", sock);
	snprintf(serve_tty_path, sizeof(serve_tty_path), "%s", tty);
	serve_on = 1;
	if (serve_setup() != 0) {
		fprintf(stderr, "gnssd: cannot set up socket=%s tty=%s\n", sock, tty);
		return 1;
	}
	fprintf(stderr, "gnssd: fanout ready socket=%s tty=%s\n",
		serve_sock_path, serve_tty_path);
	fflush(stderr);

	while (serve_running) {
		struct pollfd pfd;
		ssize_t n, i;

		/* accept readers, (re)open the pty, publish $GNZDA at 1 Hz */
		serve_service();

		pfd.fd = STDIN_FILENO;
		pfd.events = POLLIN;
		if (poll(&pfd, 1, 200) <= 0)
			continue;	/* timeout is what paces serve_service() */

		n = read(STDIN_FILENO, rbuf, sizeof(rbuf));
		if (n == 0)
			break;		/* the driver side ended */
		if (n < 0) {
			if (errno == EINTR || errno == EAGAIN)
				continue;
			break;
		}

		g_nmea_bytes += (UINT32)n;

		for (i = 0; i < n; i++) {
			pending[plen++] = (char)rbuf[i];
			if (rbuf[i] != '\n' && plen < sizeof(pending))
				continue;
			if (fanout_filter(pending, plen, sentence, sizeof(sentence),
					  &slen)) {
				serve_publish(sentence, slen);
				if (slen > 2 && !memcmp(sentence, "$GN", 3))
					g_nmea_lines++;
				if (fanout_is_receiver_nmea(sentence, slen))
					fanout_mark_started();
				g_mnl_start = 1;
			}
			plen = 0;
		}
	}
	if (plen && fanout_filter(pending, plen, sentence, sizeof(sentence), &slen))
		serve_publish(sentence, slen);

	fprintf(stderr, "gnssd: stdin ended, shutting down (published %lu bytes, %u lines)\n",
		serve_bytes, g_nmea_lines);
	serve_shutdown();
	return 0;
}
