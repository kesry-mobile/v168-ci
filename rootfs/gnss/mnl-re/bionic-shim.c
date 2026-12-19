/*
 * bionic-shim.c -- round 85.
 *
 * MTK's closed libmnl.so was built for Android/bionic.  Its DT_NEEDED libs are
 * libc.so / libstdc++.so / libm.so; a symbol diff of its 121 undefined symbols
 * against the glibc armhf runtime shows exactly two that glibc does not export:
 *
 *   __errno      bionic's errno accessor (glibc: __errno_location)
 *   __strlen_chk bionic's _FORTIFY_SOURCE strlen (glibc dropped this helper)
 *
 * Everything else (all __aeabi_* from libgcc_s, the __*_chk family, POSIX) is
 * already provided by glibc.  LD_PRELOAD this shim and the library loads.
 */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int *__errno(void)
{
	return __errno_location();
}

size_t __strlen_chk(const char *s, size_t s_len)
{
	size_t n = strlen(s);

	if (s_len != (size_t)-1 && n >= s_len) {
		fprintf(stderr, "bionic-shim: __strlen_chk overflow (%zu >= %zu)\n",
			n, s_len);
		abort();
	}
	return n;
}
