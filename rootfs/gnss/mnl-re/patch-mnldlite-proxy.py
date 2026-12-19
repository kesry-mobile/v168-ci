import sys
P = "/root/mnld-lite/mnld-lite.c"
src = open(P, encoding="utf-8").read()
if "proxy_fw" in src:
    print("already patched"); sys.exit(0)

proxy = r"""
/* ------------------------------------------------------------------ *
 * Pass-through proxy with optional reply substitution.
 *
 * The library gets one end of a socketpair; this child holds the other end and
 * forwards to the real device, so we can (a) watch the exact exchange with the
 * real firmware and (b) replace the firmware answer with a candidate frame, to
 * find out what the library does with a different boot status.
 *
 *   MNL_REALDEV=/dev/gnss0   real character device
 *   MNL_SUBST=<hex>          frame to give the library instead
 *   MNL_SUBST_N=<n>          substitute at most n replies (0 = all)
 *   MNL_SUBST_LEN=<n>        only for device replies of exactly n bytes
 * ------------------------------------------------------------------ */
static void proxy_fw(int fd, const char *dev)
{
	static unsigned char sub[1024];
	int sub_len = 0, sub_n = 0, sub_len_only = 0, done = 0;
	const char *hex = getenv("MNL_SUBST");
	unsigned char buf[4096];
	int realfd, n, i;
	struct pollfd pfd[2];

	if (getenv("MNL_SUBST_N"))
		sub_n = atoi(getenv("MNL_SUBST_N"));
	if (getenv("MNL_SUBST_LEN"))
		sub_len_only = atoi(getenv("MNL_SUBST_LEN"));
	if (hex) {
		for (i = 0; hex[i] && hex[i + 1] && sub_len < (int)sizeof(sub); i += 2) {
			int hi = hex[i], lo = hex[i + 1];

			hi = (hi <= 0x39) ? hi - 0x30 : (hi | 32) - 0x61 + 10;
			lo = (lo <= 0x39) ? lo - 0x30 : (lo | 32) - 0x61 + 10;
			if (hi < 0 || hi > 15 || lo < 0 || lo > 15)
				break;
			sub[sub_len++] = (unsigned char)((hi << 4) | lo);
		}
	}
	printf("PROXY: dev=%s subst=%d bytes n=%d only_len=%d\n",
	       dev, sub_len, sub_n, sub_len_only);
	fflush(stdout);
	realfd = open(dev, O_RDWR);
	if (realfd < 0) {
		printf("PROXY: open(%s) failed: %s\n", dev, strerror(errno));
		fflush(stdout);
		return;
	}
	pfd[0].fd = fd;     pfd[0].events = POLLIN; pfd[0].revents = 0;
	pfd[1].fd = realfd; pfd[1].events = POLLIN; pfd[1].revents = 0;
	for (;;) {
		if (poll(pfd, 2, -1) <= 0)
			continue;
		if (pfd[0].revents & (POLLIN | POLLHUP)) {
			n = read(fd, buf, sizeof(buf));
			if (n <= 0) {
				printf("PROXY: library end closed (%d)\n", n);
				fflush(stdout);
				return;
			}
			printf("PROXY: LIB->DEV %d:", n);
			for (i = 0; i < n; i++)
				printf(" %02x", buf[i]);
			printf("\n");
			fflush(stdout);
			if (write(realfd, buf, n) != n) {
				printf("PROXY: write to dev failed\n");
				fflush(stdout);
			}
		}
		if (pfd[1].revents & (POLLIN | POLLHUP)) {
			n = read(realfd, buf, sizeof(buf));
			if (n <= 0) {
				printf("PROXY: dev closed (%d)\n", n);
				fflush(stdout);
				return;
			}
			printf("PROXY: DEV->LIB %d:", n);
			for (i = 0; i < n; i++)
				printf(" %02x", buf[i]);
			printf("\n");
			fflush(stdout);
			if (sub_len && (!sub_len_only || n == sub_len_only) &&
			    (!sub_n || done < sub_n)) {
				done++;
				printf("PROXY: SUBSTITUTED reply (%d)\n", done);
				fflush(stdout);
				if (write(fd, sub, sub_len) != sub_len) {
					printf("PROXY: subst write failed\n");
					fflush(stdout);
				}
			} else if (write(fd, buf, n) != n) {
				printf("PROXY: forward to library failed\n");
				fflush(stdout);
			}
		}
	}
}
"""

anchor = "int main(int argc, char **argv)"
assert src.count(anchor) == 1
src = src.replace(anchor, proxy + "\n" + anchor)

branch = """	} else if (!strcmp(dsp_arg, "proxy")) {
		const char *dev = getenv("MNL_REALDEV") ? getenv("MNL_REALDEV") : "/dev/gnss0";
		int sv[2];

		if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv)) {
			perror("socketpair");
			return 1;
		}
		fflush(stdout);
		if (fork() == 0) {
			close(sv[1]);
			proxy_fw(sv[0], dev);
			_exit(0);
		}
		close(sv[0]);
		dsp_fd = sv[1];
		snprintf(dsp_path, sizeof(dsp_path), "%s", dev);
		printf("DSP port is a proxy to %s (fd %d)\n", dev, dsp_fd);
"""
anchor2 = """	} else if (!strcmp(dsp_arg, "pty")) {"""
assert src.count(anchor2) == 1
src = src.replace(anchor2, branch + anchor2)
open(P + ".bak-proxy", "w").write(open(P, encoding="utf-8").read())
open(P, "w").write(src)
print("patched ok")
