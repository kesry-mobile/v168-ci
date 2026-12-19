#!/usr/bin/env python3
"""Add a fake-firmware mode to mnld-lite.c so the library can be driven against
a controllable peer instead of the real CONNSYS firmware.

  ./mnld-lite fake <seconds> <clock>        dsp fd = one end of a socketpair
  MNL_FAKE_REPLY=<hex>    bytes to send back for each received frame
  MNL_FAKE_LEN=<n>        only reply to frames of exactly n bytes (0 = all)
  MNL_FAKE_ONCE=1         only reply to the first matching frame
  MNL_FAKE_DELAYMS=<ms>   delay before the reply (default 15 = what the fw does)

A socketpair (not a FIFO) is used because a FIFO echoes the writer's own bytes,
which made every earlier RX conclusion worthless.
"""
import sys

P = "/root/mnld-lite/mnld-lite.c"
src = open(P, encoding="utf-8").read()
orig = src

# ---- includes -------------------------------------------------------------
anchor = "#include <sys/stat.h>\n"
assert src.count(anchor) == 1, "include anchor"
if "#include <sys/socket.h>" not in src:
    src = src.replace(anchor, anchor + "#include <sys/socket.h>\n#include <sys/types.h>\n#include <sys/wait.h>\n")

# ---- fake_fw() ------------------------------------------------------------
fake = r'''
/* ------------------------------------------------------------------ *
 * Fake CONNSYS GNSS firmware on the far end of a socketpair.
 *
 * The real firmware answers the library's announce frame with 20 bytes about
 * 16 ms later and ignores everything else, so the defaults mirror that; the
 * point of this mode is to be able to feed *other* replies and watch what the
 * library's boot state machine does with them.
 * ------------------------------------------------------------------ */
static void fake_fw(int fd)
{
	static unsigned char rep[1024];
	const char *hex = getenv("MNL_FAKE_REPLY");
	int rep_len = 0, once = 0, delay = 15, only_len = 0;
	int n, i, hi, lo, seen = 0, matched = 0;
	unsigned char buf[4096];

	if (getenv("MNL_FAKE_ONCE")) once = atoi(getenv("MNL_FAKE_ONCE"));
	if (getenv("MNL_FAKE_DELAYMS")) delay = atoi(getenv("MNL_FAKE_DELAYMS"));
	if (getenv("MNL_FAKE_LEN")) only_len = atoi(getenv("MNL_FAKE_LEN"));
	if (hex) {
		for (i = 0; hex[i] && hex[i + 1] && rep_len < (int)sizeof(rep); i += 2) {
			hi = hex[i]; lo = hex[i + 1];
			hi = (hi <= '9') ? hi - '0' : (hi | 32) - 'a' + 10;
			lo = (lo <= '9') ? lo - '0' : (lo | 32) - 'a' + 10;
			if (hi < 0 || hi > 15 || lo < 0 || lo > 15) break;
			rep[rep_len++] = (unsigned char)((hi << 4) | lo);
		}
	}
	printf("FAKEFW: reply=%d bytes once=%d delay=%dms only_len=%d\n",
	       rep_len, once, delay, only_len);
	fflush(stdout);
	for (;;) {
		n = read(fd, buf, sizeof(buf));
		if (n <= 0) {
			printf("FAKEFW: read %d -> exit\n", n);
			fflush(stdout);
			return;
		}
		printf("FAKEFW: RX %d:", n);
		for (i = 0; i < n; i++)
			printf(" %02x", buf[i]);
		printf("\n");
		fflush(stdout);
		seen++;
		if (!rep_len)
			continue;
		if (only_len && n != only_len)
			continue;
		if (once && matched)
			continue;
		matched++;
		if (delay > 0)
			usleep(delay * 1000);
		if (write(fd, rep, rep_len) != rep_len) {
			printf("FAKEFW: write failed\n");
			fflush(stdout);
			return;
		}
		printf("FAKEFW: TX %d\n", rep_len);
		fflush(stdout);
	}
}

'''
main_anchor = "int main(int argc, char **argv)\n"
assert src.count(main_anchor) == 1, "main anchor"
if "static void fake_fw(int fd)" not in src:
    src = src.replace(main_anchor, fake + main_anchor)

# ---- new dsp branch -------------------------------------------------------
dsp_anchor = '\tif (!strcmp(dsp_arg, "pty")) {\n'
assert src.count(dsp_anchor) == 1, "dsp branch anchor"
new_branch = '''\tif (!strcmp(dsp_arg, "fake")) {
\t\tint sv[2];

\t\tif (socketpair(AF_UNIX, SOCK_STREAM, 0, sv)) {
\t\t\tperror("socketpair");
\t\t\treturn 1;
\t\t}
\t\tfflush(stdout);
\t\tif (fork() == 0) {
\t\t\tclose(sv[1]);
\t\t\tfake_fw(sv[0]);
\t\t\t_exit(0);
\t\t}
\t\tclose(sv[0]);
\t\tdsp_fd = sv[1];
\t\tprintf("DSP port is a fake-firmware socketpair (fd %d)\\n", dsp_fd);
\t} else if (!strcmp(dsp_arg, "pty")) {
'''
if 'strcmp(dsp_arg, "fake")' not in src:
    src = src.replace(dsp_anchor, new_branch)

if src == orig:
    print("nothing changed")
else:
    assert 'strcmp(dsp_arg, "fake")' in src
    assert "static void fake_fw(int fd)" in src
    assert "#include <sys/socket.h>" in src
    open(P, "w", encoding="utf-8").write(src)
    print("patched %s (%d -> %d bytes)" % (P, len(orig), len(src)))
