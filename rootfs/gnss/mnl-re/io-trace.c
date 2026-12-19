/*
 * io-trace.c -- round 85: what does MTK's libmnl.so actually do with the
 * GNSS fd?
 *
 * The kernel side is proven good: a plain reader that sends the same MNL boot
 * frame out of /dev/gnss0 gets the firmware's answer in ~20 ms.  The library
 * still says MNL_INIT_FAIL, so the question moved inside the process: does the
 * library read the fd at all, with what size/timeout, and does it get the
 * bytes?  LD_PRELOAD this shim together with the bionic shim and the library's
 * own file descriptor traffic is written to /tmp/io-trace.log.
 *
 * Build: arm-linux-gnueabihf-gcc -O2 -fPIC -shared -o libiotrace.so io-trace.c -ldl
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/select.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <unistd.h>

static int (*real_open)(const char *, int, ...);
static int (*real_openat)(int, const char *, int, ...);
static int (*real_close)(int);
static ssize_t (*real_read)(int, void *, size_t);
static ssize_t (*real_write)(int, const void *, size_t);
static int (*real_poll)(struct pollfd *, nfds_t, int);
static int (*real_select)(int, fd_set *, fd_set *, fd_set *,
			  struct timeval *);
static int (*real_ioctl)(int, unsigned long, ...);
static off_t (*real_lseek)(int, off_t, int);

static int trace_fd = -1;

static void tlog(const char *fmt, ...)
{
	char buf[512];
	va_list ap;
	int n;

	va_start(ap, fmt);
	n = vsnprintf(buf, sizeof(buf), fmt, ap);
	va_end(ap);
	if (trace_fd >= 0 && n > 0)
		(void)syscall(SYS_write, trace_fd, buf, (size_t)n);
}

static void hexpref(char *out, size_t outsz, const unsigned char *p, size_t n)
{
	size_t i, o = 0;

	for (i = 0; i < n && o + 4 < outsz; i++)
		o += (size_t)snprintf(out + o, outsz - o, "%02x ", p[i]);
}

__attribute__((constructor)) static void io_trace_init(void)
{
	real_open = dlsym(RTLD_NEXT, "open");
	real_openat = dlsym(RTLD_NEXT, "openat");
	real_close = dlsym(RTLD_NEXT, "close");
	real_read = dlsym(RTLD_NEXT, "read");
	real_write = dlsym(RTLD_NEXT, "write");
	real_poll = dlsym(RTLD_NEXT, "poll");
	real_select = dlsym(RTLD_NEXT, "select");
	real_ioctl = dlsym(RTLD_NEXT, "ioctl");
	real_lseek = dlsym(RTLD_NEXT, "lseek");

	if (real_open)
		trace_fd = real_open("/tmp/io-trace.log",
				     O_WRONLY | O_CREAT | O_TRUNC, 0644);
	tlog("== io-trace start ==\n");
}

int open(const char *path, int flags, ...)
{
	mode_t mode = 0;
	va_list ap;
	int fd;

	va_start(ap, flags);
	mode = (mode_t)va_arg(ap, int);
	va_end(ap);

	if (!real_open)
		real_open = dlsym(RTLD_NEXT, "open");
	fd = real_open(path, flags, mode);
	tlog("open(%s, 0x%x) = %d\n", path, flags, fd);
	return fd;
}

int openat(int dirfd, const char *path, int flags, ...)
{
	mode_t mode = 0;
	va_list ap;
	int fd;

	va_start(ap, flags);
	mode = (mode_t)va_arg(ap, int);
	va_end(ap);

	if (!real_openat)
		real_openat = dlsym(RTLD_NEXT, "openat");
	fd = real_openat(dirfd, path, flags, mode);
	tlog("openat(%d, %s, 0x%x) = %d\n", dirfd, path, flags, fd);
	return fd;
}

int close(int fd)
{
	if (!real_close)
		real_close = dlsym(RTLD_NEXT, "close");
	tlog("close(%d)\n", fd);
	return real_close(fd);
}

ssize_t read(int fd, void *buf, size_t count)
{
	ssize_t n;
	char hex[3 * 24 + 4];

	if (!real_read)
		real_read = dlsym(RTLD_NEXT, "read");
	n = real_read(fd, buf, count);
	if (fd > 2) {
		hex[0] = '\0';
		if (n > 0)
			hexpref(hex, sizeof(hex), buf, (size_t)(n < 24 ? n : 24));
		tlog("read(%d, %zu) = %zd %s%s\n", fd, count, n, hex,
		     n < 0 ? strerror(errno) : "");
	}
	return n;
}

ssize_t write(int fd, const void *buf, size_t count)
{
	ssize_t n;
	char hex[3 * 24 + 4];

	if (!real_write)
		real_write = dlsym(RTLD_NEXT, "write");
	n = real_write(fd, buf, count);
	if (fd > 2 && fd != trace_fd) {
		hex[0] = '\0';
		if (count > 0)
			hexpref(hex, sizeof(hex), buf, count < 24 ? count : 24);
		tlog("write(%d, %zu) = %zd %s%s\n", fd, count, n, hex,
		     n < 0 ? strerror(errno) : "");
	}
	return n;
}

int poll(struct pollfd *fds, nfds_t nfds, int timeout)
{
	int r;
	nfds_t i;

	if (!real_poll)
		real_poll = dlsym(RTLD_NEXT, "poll");
	r = real_poll(fds, nfds, timeout);
	if (r > 0) {
		for (i = 0; i < nfds; i++) {
			if (fds[i].fd <= 2)
				continue;
			if (fds[i].revents)
				tlog("poll fd=%d events=0x%x revents=0x%x to=%d\n",
				     fds[i].fd, fds[i].events, fds[i].revents,
				     timeout);
		}
	}
	return r;
}

int select(int nfds, fd_set *rd, fd_set *wr, fd_set *ex,
	   struct timeval *to)
{
	int r, i;

	if (!real_select)
		real_select = dlsym(RTLD_NEXT, "select");
	r = real_select(nfds, rd, wr, ex, to);
	if (r > 0) {
		for (i = 3; i < nfds; i++) {
			if (rd && FD_ISSET(i, rd))
				tlog("select fd=%d readable\n", i);
			if (wr && FD_ISSET(i, wr))
				tlog("select fd=%d writable\n", i);
		}
	}
	return r;
}

int ioctl(int fd, unsigned long req, ...)
{
	va_list ap;
	void *arg;
	int r;

	va_start(ap, req);
	arg = va_arg(ap, void *);
	va_end(ap);

	if (!real_ioctl)
		real_ioctl = dlsym(RTLD_NEXT, "ioctl");
	r = real_ioctl(fd, req, arg);
	if (fd > 2)
		tlog("ioctl(%d, 0x%lx) = %d\n", fd, req, r);
	return r;
}

off_t lseek(int fd, off_t off, int whence)
{
	off_t r;

	if (!real_lseek)
		real_lseek = dlsym(RTLD_NEXT, "lseek");
	r = real_lseek(fd, off, whence);
	if (fd > 2)
		tlog("lseek(%d, %ld, %d) = %ld\n", fd, (long)off, whence, (long)r);
	return r;
}
