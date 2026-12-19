// SPDX-License-Identifier: GPL-2.0
/*
 * Round 85 step 1 - can we load MTK's real GNSS library on the phone?
 *
 * libmnl.so is an ARM32 (EABI5) shared object whose only NEEDED entries are
 * libc.so / libstdc++.so / libm.so and whose 120 undefined symbols are all
 * plain POSIX + compiler-runtime helpers (no __android_log_print, no
 * property_get).  So it is expected to run against a normal glibc armhf
 * runtime - this program checks exactly that: dlopen it RTLD_NOW (i.e. every
 * undefined symbol must resolve right now) and look up the MNL entry points
 * the open-source mnld sibling calls.
 *
 *   usage: ./load [path-to-libmnl.so]
 */
#include <dlfcn.h>
#include <stdio.h>

static const char *const syms[] = {
	"mtk_gps_mnl_run",
	"mtk_gps_mnl_stop",
	"mtk_gps_sys_function_register",
	"mtk_gps_sys_function_unregister",
	"mtk_gps_set_position",
	"mtk_gps_set_ephemeris",
	"mtk_gps_set_time",
	"mtk_gps_get_position",
	"mtk_gps_get_sv_info",
	"mtk_gps_data_input",
	"mtk_gps_nmea_input",
	"mtk_gps_mnl_ver",
	"mtk_agps_agent_init",
	NULL,
};

int main(int argc, char **argv)
{
	const char *path = argc > 1 ? argv[1] : "/opt/armhf/lib/libmnl.so";
	void *h;
	int i, missing = 0;

	printf("loading %s\n", path);
	fflush(stdout);

	h = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
	if (!h) {
		printf("dlopen FAILED: %s\n", dlerror());
		return 1;
	}
	printf("dlopen OK (all undefined symbols resolved)\n");

	for (i = 0; syms[i]; i++) {
		void *p = dlsym(h, syms[i]);

		printf("  %-34s %s\n", syms[i], p ? "found" : "MISSING");
		if (!p)
			missing++;
	}

	printf("missing: %d/%d\n", missing, i);
	return 0;
}
