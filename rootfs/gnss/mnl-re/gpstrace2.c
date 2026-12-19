/*
 * gpstrace.c -- freestanding LD_PRELOAD tracer for Android's mnld (v2).
 *
 * v1 lost its usefulness to thread interleaving: every log line was written in
 * several write(2) calls, so a multi-threaded mnld produced mangled lines.
 * v2 builds each line in a local buffer and writes it once, and only traces the
 * descriptors it cares about (anything whose path mentions "stpgps"/"gps"), so
 * the capture is the DSP-port byte stream and nothing else.
 *
 * Freestanding on purpose: mnld is a bionic process, an LD_PRELOAD library with
 * libc.so.6 in DT_NEEDED cannot be loaded at all.  Every call is forwarded with
 * a raw syscall; the log is written with the write(2) syscall directly.
 *
 * Build:
 *   arm-linux-gnueabihf-gcc -O2 -fPIC -shared -nostdlib -nostartfiles \
 *       -o libgpstrace2.so gpstrace2.c
 * Run:
 *   LD_PRELOAD=/data/local/tmp/libgpstrace2.so /system/xbin/mnld
 * Output: /data/local/tmp/gpstrace2.log
 */

#define SYS_read   3
#define SYS_write  4
#define SYS_open   5
#define SYS_close  6
#define SYS_ioctl  54
#define SYS_openat 322
#define SYS_poll   168

static inline long sc3(long n, long a, long b, long c)
{
	register long r7 __asm__("r7") = n;
	register long r0 __asm__("r0") = a;
	register long r1 __asm__("r1") = b;
	register long r2 __asm__("r2") = c;

	__asm__ volatile ("svc #0"
			  : "+r"(r0)
			  : "r"(r7), "r"(r1), "r"(r2)
			  : "memory");
	return r0;
}

/* ---------------------------------------------------------------- line buf */
struct lb {
	char b[1200];
	int n;
};

static void lc(struct lb *l, char c)
{
	if (l->n < (int)sizeof(l->b) - 1)
		l->b[l->n++] = c;
}

static void ls(struct lb *l, const char *s)
{
	while (s && *s)
		lc(l, *s++);
}

static void lint(struct lb *l, long v)
{
	char t[24];
	int i = 0;

	if (v < 0) {
		lc(l, '-');
		v = -v;
	}
	if (v == 0) {
		lc(l, '0');
		return;
	}
	while (v > 0 && i < 22) {
		t[i++] = (char)('0' + (v % 10));
		v /= 10;
	}
	while (i > 0)
		lc(l, t[--i]);
}

static void lhex(struct lb *l, const unsigned char *p, unsigned n)
{
	static const char d[] = "0123456789abcdef";
	unsigned i;

	for (i = 0; i < n && l->n < (int)sizeof(l->b) - 4; i++) {
		lc(l, d[p[i] >> 4]);
		lc(l, d[p[i] & 15]);
		lc(l, ' ');
	}
}

static int logfd = -1;

static void flush_line(struct lb *l, int tid)
{
	if (logfd < 0)
		return;
	/* prefix the thread id so interleaved runs remain readable */
	{
		char pre[16];
		int i, k = 0;

		pre[k++] = '[';
		if (tid == 0) {
			pre[k++] = '?';
		} else {
			char t[12];
			int j = 0;

			while (tid > 0 && j < 10) {
				t[j++] = (char)('0' + tid % 10);
				tid /= 10;
			}
			while (j > 0)
				pre[k++] = t[--j];
		}
		pre[k++] = ']';
		pre[k++] = ' ';
		(void)sc3(SYS_write, logfd, (long)pre, k);
	}
	if (l->n)
		(void)sc3(SYS_write, logfd, (long)l->b, l->n);
	(void)sc3(SYS_write, logfd, (long)"\n", 1);
}

/* ------------------------------------------------------------- fd tracking */
#define NFD 256
static char fdpath[NFD][80];

static int interesting(const char *p)
{
	int i;

	if (!p)
		return 0;
	for (i = 0; p[i]; i++) {
		if (p[i] == 'g' && p[i + 1] == 'p' && p[i + 2] == 's')
			return 1;
		if (p[i] == 's' && p[i + 1] == 't' && p[i + 2] == 'p')
			return 1;
	}
	return 0;
}

static void remember(int fd, const char *path)
{
	int i;

	if (fd >= 0 && fd < NFD) {
		for (i = 0; i < 79; i++) {
			fdpath[fd][i] = path[i];
			if (!path[i])
				break;
		}
		fdpath[fd][79] = 0;
	}
}

static const char *name_of(int fd)
{
	if (fd >= 0 && fd < NFD)
		return fdpath[fd];
	return "";
}

static int traced_fd(int fd)
{
	return fd >= 0 && fd < NFD && interesting(fdpath[fd]);
}

__attribute__((constructor)) static void gpstrace_init(void)
{
	logfd = (int)sc3(SYS_open, (long)"/data/local/tmp/gpstrace2.log",
			 0x241 /*O_WRONLY|O_CREAT|O_TRUNC*/, 0644);
	if (logfd >= 0)
		(void)sc3(SYS_write, logfd, (long)"== gpstrace2 start ==\n", 21);
}

int open(const char *path, int flags, int mode)
{
	long r = sc3(SYS_open, (long)path, flags, mode);
	int fd = (int)r;
	struct lb l;

	if (path && interesting(path)) {
		l.n = 0;
		ls(&l, "open(");
		ls(&l, path);
		ls(&l, ") = ");
		lint(&l, r);
		flush_line(&l, 0);
	}
	remember(fd, path ? path : "");
	return fd;
}

int openat(int dirfd, const char *path, int flags, int mode)
{
	long r = sc3(SYS_openat, dirfd, (long)path, flags);
	int fd = (int)r;
	struct lb l;

	if (path && interesting(path)) {
		l.n = 0;
		ls(&l, "openat(");
		ls(&l, path);
		ls(&l, ") = ");
		lint(&l, r);
		flush_line(&l, 0);
	}
	remember(fd, path ? path : "");
	return fd;
}

int open64(const char *path, int flags, int mode) __attribute__((alias("open")));

int __open_2(const char *path, int flags)
{
	return open(path, flags, 0);
}

int close(int fd)
{
	struct lb l;

	if (traced_fd(fd)) {
		l.n = 0;
		ls(&l, "close(");
		lint(&l, fd);
		ls(&l, ")");
		flush_line(&l, 0);
		fdpath[fd][0] = 0;
	}
	return (int)sc3(SYS_close, fd, 0, 0);
}

long read(int fd, void *buf, unsigned long count)
{
	long n;
	int tid = (int)sc3(224 /*gettid*/, 0, 0, 0);

	n = sc3(SYS_read, fd, (long)buf, count);
	if (traced_fd(fd)) {
		struct lb l;

		l.n = 0;
		ls(&l, "dev->host ");
		if (n < 0)
			ls(&l, "ERR ");
		lint(&l, n);
		if (n > 0) {
			ls(&l, ": ");
			lhex(&l, (const unsigned char *)buf, (unsigned)n);
		}
		flush_line(&l, tid);
	}
	return n;
}

long write(int fd, const void *buf, unsigned long count)
{
	long n;
	int tid = (int)sc3(224, 0, 0, 0);

	if (traced_fd(fd) && fd != logfd) {
		struct lb l;

		l.n = 0;
		ls(&l, "host->dev ");
		lint(&l, (long)count);
		ls(&l, ": ");
		lhex(&l, (const unsigned char *)buf, (unsigned)count);
		flush_line(&l, tid);
	}
	n = sc3(SYS_write, fd, (long)buf, count);
	return n;
}

long ioctl(int fd, unsigned long req, void *arg)
{
	long r;
	int tid = (int)sc3(224, 0, 0, 0);

	r = sc3(SYS_ioctl, fd, (long)req, (long)arg);
	if (traced_fd(fd)) {
		struct lb l;

		l.n = 0;
		ls(&l, "ioctl ");
		lint(&l, (long)(req & 0xffff));
		ls(&l, " = ");
		lint(&l, r);
		flush_line(&l, tid);
	}
	return r;
}

int poll(void *fds, unsigned long nfds, int timeout)
{
	return (int)sc3(SYS_poll, (long)fds, nfds, timeout);
}
