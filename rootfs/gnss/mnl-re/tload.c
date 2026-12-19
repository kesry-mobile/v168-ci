/* tload.c - round 85 step 1.
 *
 * Prove that MTK's closed Android libmnl.so can be loaded by a glibc armhf
 * process running natively (AArch32 EL0) on the mainline arm64 kernel.
 *
 * libmnl.so is linked BIND_NOW/DF_NOW, so RTLD_NOW resolves *every* relocation
 * at load time: a successful dlopen() proves all 120 of its undefined symbols
 * (pure POSIX + __aeabi_*) are satisfied by the glibc runtime we ship.
 */
#include <dlfcn.h>
#include <stdio.h>

static const char *names[] = {
	"mtk_gps_mnl_run",
	"mtk_gps_mnl_stop",
	"mtk_gps_sys_function_register",
	"mtk_gps_data_input",
	"mtk_gps_get_position",
	"mtk_gps_get_sv_info",
	"mtk_gps_get_time",
	"mtk_gps_get_rtc_info",
	"mtk_gps_set_position",
	"mtk_gps_set_time",
	"mtk_gps_get_param",
	"mtk_gps_set_param",
	"MTK_Bee_Enable_BEE",
	NULL
};

int main(int argc, char **argv)
{
	const char *lib = argc > 1 ? argv[1] : "/opt/armhf/libmnl.so";
	void *h;
	int i, miss = 0;

	printf("TESTLOAD lib=%s\n", lib);
	dlerror();
	h = dlopen(lib, RTLD_NOW | RTLD_GLOBAL);
	if (!h) {
		printf("RESULT=DLOPEN-FAIL %s\n", dlerror());
		return 1;
	}
	printf("RESULT=DLOPEN-OK\n");

	for (i = 0; names[i]; i++) {
		void *s = dlsym(h, names[i]);
		printf("SYM %-32s %s\n", names[i], s ? "ok" : "MISSING");
		if (!s)
			miss++;
	}
	printf("STATE=load-done missing=%d\n", miss);
	return 0;
}
