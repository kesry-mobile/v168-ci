/* --------------------------------------------------------------- serve mode */
/*
 * Daemon mode (`mnld-lite serve <socket> <tty>`).
 *
 * Exactly the same bring-up as the test modes, but the NMEA the library hands
 * us in cb_nmea_output_to_app() is published to whatever needs a location:
 *
 *   socket   a Unix stream socket, which is what GeoClue reads when its
 *            /etc/geoclue/geoclue.conf carries
 *                [network-nmea]
 *                enable=true
 *                nmea-socket=/run/v168-gnss.sock
 *            (that is the same shape pmOS uses for gnss-share).
 *   tty      a pty whose slave gets symlinked to a stable path, for gpsd:
 *                /dev/default/gpsd: DEVICES="/dev/ttyGNSS0"
 *            A pty is used because the receiver is *serial-like* to gpsd: it
 *            only ever needs a plain NMEA byte stream.
 *
 * Both outputs are best effort.  A slow, stalled or absent reader must never
 * block the GNSS callbacks (the library calls them from its own threads and
 * would stall the DSP handshake), so every write is non-blocking and a client
 * that cannot keep up is dropped instead of throttling the receiver.
 */

#define SERVE_MAX_CLIENTS	8
#define SERVE_GROUP		"geoclue"
#define DEFAULT_SERVE_SOCK	"/run/v168-gnss.sock"
#define SERVE_TTY_GROUP		"gpsd"

/* Helpers defined further down (open_pty) or further up (now_s); serve_on
 * itself is declared next to the NMEA counters, before the callbacks use it. */
static double now_s(void);
static int open_pty(char *slave, size_t slave_len);
static void serve_publish_zda(double now);

static int serve_listen = -1;
static int serve_client[SERVE_MAX_CLIENTS];
static int serve_tty_master = -1;
static char serve_sock_path[160];
static char serve_tty_path[160];
static char serve_tty_slave[128];
static volatile sig_atomic_t serve_running = 1;
static unsigned long serve_bytes;

static void serve_stop(int sig)
{
	(void)sig;
	serve_running = 0;
}

static int serve_set_nonblock(int fd)
{
	int fl = fcntl(fd, F_GETFL, 0);

	if (fl < 0)
		return -1;
	return fcntl(fd, F_SETFL, fl | O_NONBLOCK);
}

/* Create the gpsd pty and (re)point the stable path at its slave. */
static int serve_open_tty(void)
{
	char slave[128];
	int master;

	master = open_pty(slave, sizeof(slave));
	if (master < 0)
		return -1;

	serve_set_nonblock(master);
	snprintf(serve_tty_slave, sizeof(serve_tty_slave), "%s", slave);

	if (serve_tty_path[0]) {
		struct group *gg = getgrnam(SERVE_TTY_GROUP);

		if (!gg)
			gg = getgrnam("dialout");
		/* gpsd runs as its own user, but a fresh pty slave is root-only */
		if (chmod(serve_tty_slave, 0660))
			fprintf(stderr, "gnssd: chmod(%s, 0660): %s\n",
				serve_tty_slave, strerror(errno));
		if (gg && chown(serve_tty_slave, (uid_t)-1, gg->gr_gid))
			fprintf(stderr, "gnssd: chown(%s, %s): %s\n",
				serve_tty_slave, gg->gr_name, strerror(errno));

		unlink(serve_tty_path);
		if (symlink(serve_tty_slave, serve_tty_path))
			fprintf(stderr, "gnssd: symlink(%s -> %s): %s\n",
				serve_tty_path, serve_tty_slave, strerror(errno));
		else
			fprintf(stderr, "gnssd: gpsd device %s -> %s (group %s)\n",
				serve_tty_path, serve_tty_slave,
				gg ? gg->gr_name : "-");
	}
	return master;
}

/*
 * Diagnostics for a silent death.  The library spawns threads of its own and
 * has ended the whole process at least once (systemd saw a clean status 0,
 * with none of our own shutdown messages).  on_exit() is only run by exit(),
 * never by _exit() or a signal, so its marker distinguishes "the library called
 * exit()" from "our serve loop ended"; the SIGCHLD handler reports the DSP
 * proxy child, which the parent otherwise never watches.
 */
static void serve_on_exit(int status, void *arg)
{
	(void)arg;
	fprintf(stderr, "gnssd: exit(%d) called inside the process "
		"(library thread, not our serve loop)\n", status);
	fflush(stderr);
}

static void serve_child_exit(int sig)
{
	int status = 0;
	pid_t p;

	(void)sig;
	while ((p = waitpid(-1, &status, WNOHANG)) > 0)
		fprintf(stderr, "gnssd: child %d gone (%s %d)\n", (int)p,
			WIFSIGNALED(status) ? "signal" : "status",
			WIFSIGNALED(status) ? WTERMSIG(status)
					   : WEXITSTATUS(status));
	fflush(stderr);
}

static int serve_setup(void)
{
	struct sockaddr_un sa;
	struct group *gr;
	int fd, i;

	for (i = 0; i < SERVE_MAX_CLIENTS; i++)
		serve_client[i] = -1;

	unlink(serve_sock_path);
	fd = socket(AF_UNIX, SOCK_STREAM, 0);
	if (fd < 0) {
		perror("socket(AF_UNIX)");
		return -1;
	}

	memset(&sa, 0, sizeof(sa));
	sa.sun_family = AF_UNIX;
	/* binding a silently truncated path would put the socket somewhere
	 * else entirely, so refuse the path instead. */
	if (strlen(serve_sock_path) >= sizeof(sa.sun_path)) {
		fprintf(stderr, "gnssd: socket path too long: %s\n",
			serve_sock_path);
		close(fd);
		return -1;
	}
	memcpy(sa.sun_path, serve_sock_path, strlen(serve_sock_path) + 1);
	if (bind(fd, (struct sockaddr *)&sa, sizeof(sa)) < 0) {
		perror(serve_sock_path);
		close(fd);
		return -1;
	}
	if (chmod(serve_sock_path, 0660))
		fprintf(stderr, "gnssd: chmod(%s): %s\n", serve_sock_path,
			strerror(errno));

	/* GeoClue runs as its own user; it may only read the socket if it is in
	 * this group (the socket is 0660). */
	gr = getgrnam(SERVE_GROUP);
	if (gr) {
		if (chown(serve_sock_path, (uid_t)-1, gr->gr_gid))
			fprintf(stderr, "gnssd: chown(%s, %s): %s\n",
				serve_sock_path, SERVE_GROUP, strerror(errno));
	} else {
		fprintf(stderr, "gnssd: group %s not present, socket stays root:root\n",
			SERVE_GROUP);
	}

	if (listen(fd, 4) < 0) {
		perror("listen");
		close(fd);
		return -1;
	}
	serve_set_nonblock(fd);
	serve_listen = fd;

	/*
	 * The gpsd pty is created lazily, on the first serve_service() turn: it must
	 * come *after* the library has created its own two ptys.  Creating it here
	 * handed out the lowest free slave number, which the library's ptys then
	 * reused, leaving /dev/ttyGNSS0 pointing at the library's port, not ours.
	 */

	signal(SIGTERM, serve_stop);
	signal(SIGINT, serve_stop);
	signal(SIGPIPE, SIG_IGN);	/* readers come and go */
	/* The MTK library is free to call exit() from its own threads; that would
	 * skip our cleanup and make the daemon look like it exited on purpose.
	 * These two hooks make the next occurrence unambiguous in the journal. */
	signal(SIGCHLD, serve_child_exit);
	on_exit(serve_on_exit, NULL);

	fprintf(stderr, "gnssd: ready socket=%s tty=%s (group=%s)\n",
		serve_sock_path, serve_tty_path, gr ? SERVE_GROUP : "-");
	return 0;
}

static void serve_drop_client(int idx)
{
	if (serve_client[idx] >= 0) {
		close(serve_client[idx]);
		serve_client[idx] = -1;
	}
}

/* Called from the NMEA callback: fan the bytes out, never block, never fail. */
static void serve_publish(const char *buf, size_t len)
{
	int i;

	if (!serve_on)
		return;

	if (serve_tty_master >= 0 &&
	    write(serve_tty_master, buf, len) < 0 &&
	    errno != EAGAIN && errno != EWOULDBLOCK &&
	    errno != EINTR && errno != EIO) {
		/* the pty died (or gpsd closed it in a way that killed the pair) */
		fprintf(stderr, "gnssd: pty write failed (%s), reopening\n",
			strerror(errno));
		close(serve_tty_master);
		serve_tty_master = -1;
	}

	for (i = 0; i < SERVE_MAX_CLIENTS; i++) {
		if (serve_client[i] < 0)
			continue;
		if (write(serve_client[i], buf, len) < 0 &&
		    errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
			fprintf(stderr, "gnssd: client %d gone (%s)\n",
				serve_client[i], strerror(errno));
			serve_drop_client(i);
		}
	}
	serve_bytes += len;
}

/* Housekeeping, called every main-loop turn: accept readers, keep the pty. */
static void serve_service(void)
{
	static double next_report;
	double t = now_s();
	struct pollfd pfd;
	int fd, i;

	if (serve_tty_master < 0)
		serve_tty_master = serve_open_tty();

	pfd.fd = serve_listen;
	pfd.events = POLLIN;
	if (serve_listen >= 0 && poll(&pfd, 1, 0) > 0 &&
	    (pfd.revents & POLLIN)) {
		fd = accept(serve_listen, NULL, NULL);
		if (fd >= 0) {
			serve_set_nonblock(fd);
			for (i = 0; i < SERVE_MAX_CLIENTS; i++)
				if (serve_client[i] < 0)
					break;
			if (i < SERVE_MAX_CLIENTS) {
				serve_client[i] = fd;
				fprintf(stderr, "gnssd: client %d connected\n", fd);
			} else {
				fprintf(stderr, "gnssd: too many clients, dropping %d\n", fd);
				close(fd);
			}
		}
	}

	serve_publish_zda(t);

	if (t >= next_report) {
		int n = 0;

		for (i = 0; i < SERVE_MAX_CLIENTS; i++)
			if (serve_client[i] >= 0)
				n++;
		fprintf(stderr, "gnssd: clients=%d nmea_bytes=%u nmea_lines=%u published=%lu fix=%u\n",
			n, g_nmea_bytes, g_nmea_lines, serve_bytes, g_fix_ready);
		next_report = t + 60.0;
	}
}

static void serve_shutdown(void)
{
	int i;

	for (i = 0; i < SERVE_MAX_CLIENTS; i++)
		serve_drop_client(i);
	if (serve_listen >= 0) {
		close(serve_listen);
		serve_listen = -1;
		unlink(serve_sock_path);
	}
	if (serve_tty_master >= 0) {
		close(serve_tty_master);
		serve_tty_master = -1;
	}
	if (serve_tty_path[0])
		unlink(serve_tty_path);
	fprintf(stderr, "gnssd: stopped (published %lu bytes)\n", serve_bytes);
}

/*
 * The library keeps its NVRAM state in <workdir>/mtkgps.dat and *reads it back*
 * on the next start.  A run that was killed (or crashed) while writing it
 * leaves a file the library chokes on: mtk_gps_mnl_run() still reports
 * MNL_INIT_SUCCESS (18), it just never announces MNL_START, never talks to the
 * DSP, closes the fd and then dies in its own teardown.
 *
 * Detecting that is easy and unambiguous -- MTK_GPS_MSG_MNL_START is the
 * library telling us the DSP is up -- so if it has not arrived after a while
 * we move the state file aside and exit with a dedicated code; systemd's
 * Restart=always starts us again with a clean slate.  The co-clock calibration
 * that really matters is passed in init_cfg by the caller, not read from here.
 */
#define SERVE_BRINGUP_TIMEOUT	25.0
#define SERVE_EXIT_BAD_NVRAM	75

static void serve_check_bringup(double t_start)
{
	char from[300], to[336];
	struct timespec ts;

	if (!serve_on || g_mnl_start)
		return;
	if (now_s() - t_start < SERVE_BRINGUP_TIMEOUT)
		return;

	clock_gettime(CLOCK_REALTIME, &ts);
	snprintf(from, sizeof(from), "%s/mtkgps.dat", g_workdir);
	snprintf(to, sizeof(to), "%s/mtkgps.dat.bad-%lld", g_workdir,
		 (long long)ts.tv_sec);
	if (rename(from, to) == 0)
		fprintf(stderr,
			"gnssd: no MNL_START after %.0fs: moved the saved NVRAM state aside (%s) and restarting\n",
			SERVE_BRINGUP_TIMEOUT, to);
	else
		fprintf(stderr,
			"gnssd: no MNL_START after %.0fs and no %s to move aside\n",
			SERVE_BRINGUP_TIMEOUT, from);
	fflush(stderr);
	serve_shutdown();
	_exit(SERVE_EXIT_BAD_NVRAM);
}

/*
 * gpsd refuses to use the time out of GGA before it has a date from ZDA or a
 * *valid* RMC ("can't use GGA time until after ZDA or RMC has supplied a
 * year"), and the date the library writes into its own RMC cannot be trusted:
 * with no fix (void RMC) it echoes the host clock, and with a real outdoor fix
 * it reported 020307 while the true date was 2026-10-16.  Deriving the system
 * clock *from* the fix would therefore be dangerous, so this daemon never sets
 * the clock -- it only publishes a date, and takes that from the host clock,
 * i.e. the same UTC every other program on the phone sees.
 *
 * This device has no RTC at all (no /dev/rtc0, "RTC time: n/a"), so the host
 * clock has to be brought in at boot by NTP/fake-hwclock; see docs/28.  A clock
 * that was never set (1970, or the build epoch) is worse than no date at all,
 * hence SERVE_ZDA_MIN_YEAR.  SERVE_ZDA=off disables ZDA completely,
 * SERVE_ZDA=on publishes it whatever the clock says.
 */
#define SERVE_ZDA_MIN_YEAR	2020

static int serve_zda_enabled(void)
{
	static int on = -1;
	const char *e;

	if (on < 0) {
		e = getenv("SERVE_ZDA");
		on = !(e && (!strcmp(e, "0") || !strcmp(e, "off")));
	}
	return on;
}

/* $GNZDA,hhmmss.ss,dd,mm,yyyy,zh,zm*hh -- the standard "what day is it"
 * sentence, once a second, so gpsd can date the GGA times. */
static void serve_publish_zda(double now)
{
	static double next;
	char body[96], line[112];
	struct tm tm;
	time_t secs;
	unsigned cs = 0;
	size_t i;
	int n;

	if (!serve_on || now < next)
		return;
	next = now + 1.0;
	if (!serve_zda_enabled())
		return;

	secs = time(NULL);
	if (!gmtime_r(&secs, &tm))
		return;
	if (tm.tm_year + 1900 < SERVE_ZDA_MIN_YEAR)
		return;

	n = snprintf(body, sizeof(body),
		     "GNZDA,%02d%02d%02d.00,%02d,%02d,%04d,00,00",
		     tm.tm_hour, tm.tm_min, tm.tm_sec,
		     tm.tm_mday, tm.tm_mon + 1, tm.tm_year + 1900);
	if (n <= 0 || (size_t)n >= sizeof(body))
		return;
	for (i = 0; i < (size_t)n; i++)
		cs ^= (unsigned char)body[i];

	n = snprintf(line, sizeof(line), "$%s*%02X\r\n", body, cs);
	if (n <= 0 || (size_t)n >= sizeof(line))
		return;
	serve_publish(line, (size_t)n);
}
