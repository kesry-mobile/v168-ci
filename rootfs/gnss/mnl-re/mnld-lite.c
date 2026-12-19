/*
 * mnld-lite -- run MTK's closed libmnl.so GNSS library on mainline Linux.
 *
 * MT6735 GNSS is a firmware block inside the SoC connectivity subsystem: the
 * AP must boot it and then talk to it over the STP "GPS task" transport, which
 * this port already exposes as a standard GNSS receiver (/dev/gnss0, see
 * drivers/gnss/mtk-connsys.c).  The AP side of that protocol is MTK's closed
 * library libmnl.so, whose only upstream-facing API is:
 *
 *   mtk_gps_sys_function_register(fp)   host callbacks (NMEA out, events)
 *   mtk_gps_mnl_run(init_cfg, driver_cfg)   boot the DSP and start the tasks
 *   mtk_gps_mnl_stop()
 *
 * Android's mnld does exactly this (see hw-mtk/gps/mnl/mnl_aosp/mnld/src/
 * mnld.c, function linux_gps_init()); this program is the same sequence with
 * the Android-only parts (HAL sockets, properties, NVRAM daemons, AGPS) left
 * out, so the library runs against a plain mainline userspace.
 *
 * Build: arm-linux-gnueabihf-gcc -O2 -o mnld-lite mnld-lite.c -ldl
 * Run:   LD_LIBRARY_PATH=<runtime> LD_PRELOAD=<bionic shim> \
 *        ./mnld-lite /dev/gnss0            [seconds]
 *        ./mnld-lite pty                   (local: talk to a pty, dump frames)
 *
 * The MTK headers used here come from the open-source mnld
 * (hardware/mediatek/gps/mnl/mnl_aosp/inc) and describe the ABI of the
 * library; the struct layout is checked at startup and printed, because a
 * wrong offset in driver_cfg (dsp_fd) would silently write to another fd.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include "mtk_gps_type.h"
#include "mtk_gps_sys_fp.h"
#include "mtk_gps_driver_wrapper.h"

/* ------------------------------------------------------------------ config */

#define CHIP_KEY_MT6735		0xFFFF6735	/* Denali1, = vendor WMT 0x0321 */
#define CHIP_VER_MT6735_E1	0xA0

#define DEFAULT_WORKDIR		"/var/lib/v168-gps"

static int g_verbose = 1;
static char g_workdir[256];

/* ------------------------------------------------------------- library API */

typedef MTK_GPS_BOOT_STATUS (*fn_mnl_run_t)(const MTK_GPS_INIT_CFG *,
					    const MTK_GPS_DRIVER_CFG *);
typedef void (*fn_mnl_stop_t)(void);
typedef INT32 (*fn_sys_reg_t)(MTK_GPS_SYS_FUNCTION_PTR_T *);

static fn_mnl_run_t lib_mnl_run;
static fn_mnl_stop_t lib_mnl_stop;

/* ------------------------------------------------------------- host side */

static UINT32 g_nmea_bytes;
static UINT32 g_nmea_lines;
static unsigned g_fix_ready;

static void hexdump(const char *tag, const unsigned char *buf, size_t len)
{
	size_t i;

	printf("%s %zu:", tag, len);
	for (i = 0; i < len && i < 32; i++)
		printf(" %02x", buf[i]);
	if (len > 32)
		printf(" ...");
	printf("\n");
	fflush(stdout);
}

static INT32 cb_mnl_notification(MTK_GPS_NOTIFICATION_TYPE msg)
{
	const char *name = "?";

	switch (msg) {
	case MTK_GPS_MSG_FIX_READY:		name = "FIX_READY"; break;
	case MTK_GPS_MSG_DEBUG_READY:		name = "DEBUG_READY"; break;
	case MTK_GPS_MSG_CONFIG_READY:		name = "CONFIG_READY"; break;
	case MTK_GPS_MSG_TEST_STATUS_READY:	name = "TEST_STATUS_READY"; break;
	case MTK_GPS_MSG_BUFFER_ENOUGH:		name = "BUFFER_ENOUGH"; break;
	case MTK_GPS_MSG_AGPS_RESPONSE:		name = "AGPS_RESPONSE"; break;
	case MTK_GPS_MSG_PMTK_RESPONSE:		name = "PMTK_RESPONSE"; break;
	case MTK_GPS_MSG_FIX_PROHIBITED:	name = "FIX_PROHIBITED"; break;
	case MTK_GPS_MSG_ASSIST_READY:		name = "ASSIST_READY"; break;
	case MTK_GPS_MSG_MNL_START:		name = "MNL_START"; break;
	case MTK_GPS_MSG_MNL_RESTART_NTF:	name = "MNL_RESTART_NTF"; break;
	case MTK_GPS_MSG_MNL_INIT_FAIL:		name = "MNL_INIT_FAIL"; break;
	case MTK_GPS_MSG_REQUEST_NW_LOCATION:	name = "REQUEST_NW_LOCATION"; break;
	default: break;
	}
	if (msg == MTK_GPS_MSG_FIX_READY)
		g_fix_ready = 1;

	printf("EVENT %d %s\n", (int)msg, name);
	fflush(stdout);
	return MTK_GPS_SUCCESS;
}

/* NMEA comes out here: the library formats it host-side from the DSP state. */
static INT32 cb_nmea_output_to_app(const char *buffer, UINT32 length)
{
	char line[256];
	UINT32 i;

	g_nmea_bytes += length;
	for (i = 0; i < length; i++) {
		if (buffer[i] == '\n')
			g_nmea_lines++;
	}
	if (length < sizeof(line)) {
		memcpy(line, buffer, length);
		line[length] = '\0';
		printf("NMEA %s", line);
	} else {
		printf("NMEA <large chunk %u bytes>\n", length);
	}
	fflush(stdout);
	return MTK_GPS_SUCCESS;
}

static INT32 cb_frame_sync_enable_sleep_mode(unsigned char on)
{
	if (g_verbose)
		printf("EVENT frame_sync_enable_sleep_mode(%u)\n", on);
	return MTK_GPS_SUCCESS;
}

static INT32 cb_frame_sync_meas_req_by_network(void)
{
	if (g_verbose)
		printf("EVENT frame_sync_meas_req_by_network()\n");
	return MTK_GPS_SUCCESS;
}

static INT32 cb_frame_sync_meas_req(MTK_GPS_FS_WORK_MODE mode)
{
	if (g_verbose)
		printf("EVENT frame_sync_meas_req(%d)\n", (int)mode);
	return MTK_GPS_SUCCESS;
}

static INT32 cb_agps_dispatcher(UINT16 type, UINT16 len, char *data)
{
	if (g_verbose)
		printf("EVENT agps_dispatcher(type=%u len=%u)\n", type, len);
	return MTK_GPS_SUCCESS;
}

static void cb_pmtk_cmd(UINT16 cmd)
{
	if (g_verbose)
		printf("EVENT pmtk_cmd(%u)\n", cmd);
}

/* SUPL encryption hooks are only used by the (absent) SUPL agent. */
static int cb_encrypt(unsigned char *in, unsigned char *out, unsigned int len)
{
	return 0;
}

static int cb_decrypt(unsigned char *in, unsigned char *out, unsigned int len)
{
	return 0;
}

static MTK_GPS_SYS_FUNCTION_PTR_T g_fp = {
	.sys_gps_mnl_callback			= cb_mnl_notification,
	.sys_nmea_output_to_app			= cb_nmea_output_to_app,
	.sys_frame_sync_enable_sleep_mode	= cb_frame_sync_enable_sleep_mode,
	.sys_frame_sync_meas_req_by_network	= cb_frame_sync_meas_req_by_network,
	.sys_frame_sync_meas_req		= cb_frame_sync_meas_req,
	.sys_agps_disaptcher_callback		= cb_agps_dispatcher,
	.sys_pmtk_cmd_cb			= cb_pmtk_cmd,
	.encrypt				= cb_encrypt,
	.decrypt				= cb_decrypt,
};

/* ------------------------------------------------------------ pty helpers */

static int open_pty(char *slave, size_t slave_len)
{
	int master;
	char *name;

	master = posix_openpt(O_RDWR | O_NOCTTY);
	if (master < 0) {
		perror("posix_openpt");
		return -1;
	}
	if (grantpt(master) || unlockpt(master)) {
		perror("grantpt/unlockpt");
		close(master);
		return -1;
	}
	name = ptsname(master);
	if (!name) {
		perror("ptsname");
		close(master);
		return -1;
	}
	snprintf(slave, slave_len, "%s", name);
	return master;
}

/* Local test only: dump whatever the library writes to the DSP port. */
static int g_dsp_master = -1;
static void *dsp_dump_thread(void *arg)
{
	unsigned char buf[4096];
	ssize_t n;

	for (;;) {
		n = read(g_dsp_master, buf, sizeof(buf));
		if (n < 0) {
			if (errno == EINTR)
				continue;
			break;
		}
		if (n == 0)
			break;
		hexdump("DSP-TO-HOST", buf, (size_t)n);
	}
	return NULL;
}

/* ------------------------------------------------------------------- main */

static unsigned long env_ul(const char *name, unsigned long dflt)
{
	const char *v = getenv(name);

	return v ? strtoul(v, NULL, 0) : dflt;
}

static double now_s(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

/* The library re-initialises its log system inside mtk_gps_mnl_run(), so a
 * level set before that call is thrown away.  This thread re-applies the level
 * once the library's own threads are up, repeatedly, so the boot-stage
 * narration (the text that explains *why* the DSP handshake is retried)
 * actually reaches the NMEA/debug output. */
typedef INT32 (*fn_dbg_cfg_t)(int, int);
static fn_dbg_cfg_t g_fn_dbg_cfg;

static void *dbg_thread(void *arg)
{
	static const int lvls[3] = { MTK_DBG_INFO, MTK_DBG_WRN, MTK_DBG_ERR };
	int round, t;

	(void)arg;
	if (!g_fn_dbg_cfg)
		return NULL;
	for (round = 0; round < 6; round++) {
		usleep((useconds_t)env_ul("MNL_DBG_DELAY_MS", 1200) * 1000);
		for (t = 0; t < (int)MDBG_TYPE_END; t++)
			g_fn_dbg_cfg(t, lvls[round % 3]);
		printf("DBGTHREAD: debug_config round %d (level %d) applied\n",
		       round, lvls[round % 3]);
		fflush(stdout);
	}
	return NULL;
}

/* mnld only sends mtk_gps_set_param() commands *after* mtk_gps_mnl_run(): e.g.
 * start_mnl_process() issues MTK_PARAM_CMD_WAKEUP (=17) when the library is in
 * its sleep state, and MTK_PARAM_CMD_MNL_INIT (=48) exists for kicking the MNL
 * state machine.  A harness that only calls mnl_run() never sends them, so this
 * thread replays a caller-supplied list:   MNL_SETPARAM="1500:17,1000:48"
 * (delay_ms:param, delay_ms:param, ...), each with a NULL argument. */
static void *setparam_thread(void *arg)
{
	typedef INT32 (*setp_t)(int, const void *);
	setp_t setp = (setp_t)arg;
	const char *spec = getenv("MNL_SETPARAM");
	char *dup, *tok, *save = NULL;

	if (!setp || !spec)
		return NULL;
	dup = strdup(spec);
	for (tok = strtok_r(dup, ",", &save); tok;
	     tok = strtok_r(NULL, ",", &save)) {
		int delay = 0, param = 0;

		if (sscanf(tok, "%d:%d", &delay, &param) != 2)
			continue;
		if (delay > 0)
			usleep((useconds_t)delay * 1000);
		printf("SETPARAM: mtk_gps_set_param(%d, NULL) -> %d\n", param,
		       setp(param, NULL));
		fflush(stdout);
	}
	free(dup);
	return NULL;
}
static void usage(const char *prog)
{
	fprintf(stderr,
		"usage: %s [dsp-device|pty] [runtime-seconds] [clock-type-hex]\n"
		"  dsp-device  /dev/gnss0 on the phone, or \"pty\" for a local run\n"
		"  clock-type  0xff = TCXO (default), 0xfe = co-clock\n"
		"env: MNL_WORKDIR (default %s), MNL_GNSSOP (default 3 = GPS only)\n",
		prog, DEFAULT_WORKDIR);
}

int main(int argc, char **argv)
{
	const char *dsp_arg = argc > 1 ? argv[1] : "/dev/gnss0";
	int runtime = argc > 2 ? atoi(argv[2]) : 120;
	unsigned clock_type = argc > 3 ? (unsigned)strtoul(argv[3], NULL, 0) : 0xFE;
	MTK_GPS_INIT_CFG init_cfg;
	MTK_GPS_DRIVER_CFG driver_cfg;
	const char *env;
	char nmea_slave[128] = "/dev/null";
	char nmeain_slave[128] = "/dev/null";
	char dsp_path[128];
	void *lib;
	fn_sys_reg_t lib_sys_reg;
	pthread_t dump_thread, dbg_thread_id, setparam_thread_id;
	int dsp_fd, nmea_master = -1, nmeain_master = -1;
	int rc, gnssop;

	env = getenv("MNL_WORKDIR");
	snprintf(g_workdir, sizeof(g_workdir), "%s", env ? env : DEFAULT_WORKDIR);
	gnssop = getenv("MNL_GNSSOP") ? atoi(getenv("MNL_GNSSOP")) : 2;

	/* --- workdir ------------------------------------------------------- */
	if (mkdir(g_workdir, 0755) && errno != EEXIST) {
		perror(g_workdir);
		return 1;
	}

	/* --- the MTK library ----------------------------------------------- */
	lib = dlopen("libmnl.so", RTLD_NOW | RTLD_GLOBAL);
	if (!lib) {
		fprintf(stderr, "dlopen(libmnl.so): %s\n", dlerror());
		return 1;
	}
	lib_mnl_run = (fn_mnl_run_t)dlsym(lib, "mtk_gps_mnl_run");
	lib_mnl_stop = (fn_mnl_stop_t)dlsym(lib, "mtk_gps_mnl_stop");
	lib_sys_reg = (fn_sys_reg_t)dlsym(lib, "mtk_gps_sys_function_register");
	if (!lib_mnl_run || !lib_mnl_stop || !lib_sys_reg) {
		fprintf(stderr, "libmnl.so is missing the MNL entry points\n");
		return 1;
	}

	printf("MNL-LITE start dsp=%s runtime=%ds workdir=%s clock=0x%02x gnssop=%d\n",
	       dsp_arg, runtime, g_workdir, clock_type, gnssop);
	printf("ABI sizeof(INIT_CFG)=%zu sizeof(DRIVER_CFG)=%zu\n",
	       sizeof(MTK_GPS_INIT_CFG), sizeof(MTK_GPS_DRIVER_CFG));
	printf("ABI offsetof(DRIVER_CFG.dsp_fd)=%zu .nv_file_name=%zu .dsp_port_name=%zu .nmea_port_name=%zu\n",
	       offsetof(MTK_GPS_DRIVER_CFG, dsp_fd),
	       offsetof(MTK_GPS_DRIVER_CFG, nv_file_name),
	       offsetof(MTK_GPS_DRIVER_CFG, dsp_port_name),
	       offsetof(MTK_GPS_DRIVER_CFG, nmea_port_name));
	printf("ABI offsetof(INIT_CFG.reservedx)=%zu .reservedy=%zu .GNSSOPMode=%zu .hw_Clock_Freq=%zu\n",
	       offsetof(MTK_GPS_INIT_CFG, reservedx),
	       offsetof(MTK_GPS_INIT_CFG, reservedy),
	       offsetof(MTK_GPS_INIT_CFG, GNSSOPMode),
	       offsetof(MTK_GPS_INIT_CFG, hw_Clock_Freq));
	fflush(stdout);

	/* --- DSP port ------------------------------------------------------ */
	if (!strcmp(dsp_arg, "pty")) {
		nmea_master = open_pty(dsp_path, sizeof(dsp_path));
		if (nmea_master < 0)
			return 1;
		g_dsp_master = dup(nmea_master);
		dsp_fd = open(dsp_path, O_RDWR | O_NOCTTY);
		if (dsp_fd < 0) {
			perror(dsp_path);
			return 1;
		}
		pthread_create(&dump_thread, NULL, dsp_dump_thread, NULL);
		printf("DSP port is a pty: %s\n", dsp_path);
	} else {
		snprintf(dsp_path, sizeof(dsp_path), "%s", dsp_arg);
		dsp_fd = open(dsp_path, O_RDWR);
		if (dsp_fd < 0) {
			fprintf(stderr, "open(%s): %s\n", dsp_path, strerror(errno));
			return 1;
		}
		printf("DSP port %s opened as fd %d\n", dsp_path, dsp_fd);
	}

	/* The library may write NMEA to the port it is given instead of (or in
	 * addition to) the callback, so hand it a pty we can drain. */
	nmea_master = open_pty(nmea_slave, sizeof(nmea_slave));
	nmeain_master = open_pty(nmeain_slave, sizeof(nmeain_slave));
	printf("NMEA port %s, NMEA-in port %s\n", nmea_slave, nmeain_slave);

	/* --- config, mirroring mnld.c:linux_gps_init() --------------------- */
	memset(&init_cfg, 0, sizeof(init_cfg));
	memset(&driver_cfg, 0, sizeof(driver_cfg));

	/* Every knob the sweep scripts may want to vary.  MNL_IFTYPE picks the
	 * whole transport flavour (1 = UART without flow control, which is what
	 * the open-source mnld uses; 3 = SPI, 4 = APB on integrated silicon). */
	init_cfg.if_type = (MTK_GPS_IF_TYPE)env_ul("MNL_IFTYPE",
						MTK_IF_UART_NO_HW_FLOW_CTRL);
	init_cfg.pps_mode = (MTK_GPS_PPS_MODE)env_ul("MNL_PPSMODE", MTK_PPS_DISABLE);
	init_cfg.pps_duty = (UINT16)env_ul("MNL_PPSDUTY", 100);
	init_cfg.if_link_spd = (UINT32)env_ul("MNL_LINKSPD", 115200);
	init_cfg.datum = (MTK_GPS_DATUM)env_ul("MNL_DATUM", MTK_DATUM_WGS84);
	init_cfg.dgps_mode = (MTK_GPS_DGPS_MODE)env_ul("MNL_DGPSMODE",
						       MTK_AGPS_MODE_AUTO);
	init_cfg.fix_interval = (UINT16)env_ul("MNL_FIXINT", 1000);

	/* No NVRAM readback on mainline Linux: the defaults mnld uses when the
	 * NVRAM block is unreadable (26 MHz clock, 2 ppm drift, mixer input). */
	init_cfg.hw_Clock_Freq = (UINT32)env_ul("MNL_CLKFREQ", 26000000);
	init_cfg.hw_Clock_Drift = (UINT16)env_ul("MNL_DRIFT", 2000);
	init_cfg.Int_LNA_Config = (UINT8)env_ul("MNL_LNA", 0);
	init_cfg.u1ClockType = (UINT8)clock_type;
	/* Co-clock calibration constants.  Android's mnld reads them from NVRAM
	 * ("GPS NVRam (52 * 1)"), they are per-device values and are part of the
	 * boot handshake in co-clock mode.  Defaults are this phone's own,
	 * captured from Android's mnld log (co=3f884a59 c1=be3b4fc5
	 * initU=ba5ed289 lastU=38d1b717). */
	init_cfg.C0 = (UINT32)env_ul("MNL_COC0", 0x3f884a59UL);
	init_cfg.C1 = (UINT32)env_ul("MNL_COC1", 0xbe3b4fc5UL);
	init_cfg.initU = (UINT32)env_ul("MNL_INITU", 0xba5ed289UL);
	init_cfg.lastU = (UINT32)env_ul("MNL_LASTU", 0x38d1b717UL);

	/* Chip identity, from the ported WMT driver: chipid 0x0321 (Denali1).
	 * Both the key and the version are overridable so the boot handshake can
	 * be swept (the firmware answers differently for a mismatched chip). */
	init_cfg.reservedy = (void *)(unsigned long)
		(getenv("MNL_CHIPKEY") ? strtoul(getenv("MNL_CHIPKEY"), NULL, 0)
				       : CHIP_KEY_MT6735);
	init_cfg.reservedx = getenv("MNL_CHIPVER")
		? (UINT32)strtoul(getenv("MNL_CHIPVER"), NULL, 0)
		: CHIP_VER_MT6735_E1;

	/* mnld: "ACCURACY_SNR = 1" -> init_cfg.reservedx |= 0x80000000 */
	switch (env_ul("MNL_ACCURACY_SNR", 1)) {
	case 1:  init_cfg.reservedx |= 0x80000000u; break;
	case 2:  init_cfg.reservedx |= 0x40000000u; break;
	case 3:  init_cfg.reservedx |= 0xC0000000u; break;
	default: break;
	}
	init_cfg.mtk_gps_version_mode =
		(MTK_GPS_VERSION_MODE)env_ul("MNL_VERMODE", MTK_GPS_AOSP_MODE);
	init_cfg.GNSSOPMode = (MTK_GNSS_CONFIGURATION)gnssop;

	snprintf(driver_cfg.nv_file_name, sizeof(driver_cfg.nv_file_name),
		 "%s/mtkgps.dat", g_workdir);
	snprintf(driver_cfg.dbg_file_name, sizeof(driver_cfg.dbg_file_name),
		 "%s/mnl_dbg.log", g_workdir);
	snprintf(driver_cfg.dsp_port_name, sizeof(driver_cfg.dsp_port_name),
		 "%s", dsp_path);
	snprintf(driver_cfg.nmea_port_name, sizeof(driver_cfg.nmea_port_name),
		 "%s", nmea_slave);
	snprintf(driver_cfg.nmeain_port_name, sizeof(driver_cfg.nmeain_port_name),
		 "%s", nmeain_slave);
	snprintf((char *)driver_cfg.bee_path_name,
		 sizeof(driver_cfg.bee_path_name), "%s/", g_workdir);
	snprintf((char *)driver_cfg.epo_file_name,
		 sizeof(driver_cfg.epo_file_name), "%s/EPO.DAT", g_workdir);
	snprintf((char *)driver_cfg.epo_update_file_name,
		 sizeof(driver_cfg.epo_update_file_name), "%s/EPO_UPDATE.DAT",
		 g_workdir);

	driver_cfg.DebugType = getenv("MNL_DEBUGTYPE") ?
		atoi(getenv("MNL_DEBUGTYPE")) : 0;
	driver_cfg.reserved = (UINT8)env_ul("MNL_BEE", 1);	/* BEE_enabled: 1 on Android */
	driver_cfg.gps_test_mode = 0;
	driver_cfg.u1AgpsMachine = 0;
	driver_cfg.log_file_max_size = 1024 * 1024;
	driver_cfg.log_folder_max_size = 12 * 1024 * 1024;
	driver_cfg.dsp_fd = dsp_fd;

	/* --- register the host callbacks, then boot ------------------------ */
	rc = lib_sys_reg(&g_fp);
	printf("mtk_gps_sys_function_register -> %d\n", rc);
	fflush(stdout);

	/* Turn on the library's own narration (exported symbol).  MTK's code
	 * prints the _BootDSP_UART_V2()/MNL stage messages through this hook;
	 * with level 0 the library stays silent, which is why the failing boot
	 * step was invisible until now.  MNL_DBGTYPE selects one category,
	 * 0xff = all of them. */
	/* Turn on the library's own narration (exported symbol).  MTK's code
	 * prints the boot-stage messages through this hook; with every level at
	 * 0 the library stays silent, which is why the failing boot step was
	 * invisible until now.  A first copy is applied here, and because
	 * mtk_gps_mnl_run() re-initialises the log system the dbg_thread below
	 * re-applies it once the library's threads are running. */
	{
		int dbg_lvl = (int)env_ul("MNL_DBGLEVEL", MTK_DBG_INFO);
		int dbg_ty = (int)env_ul("MNL_DBGTYPE", 0xff);
		int t;

		g_fn_dbg_cfg = (fn_dbg_cfg_t)(void *)dlsym(lib,
						"mtk_gps_sys_debug_config");
		if (g_fn_dbg_cfg && dbg_lvl) {
			if (dbg_ty == 0xff)
				for (t = 0; t < (int)MDBG_TYPE_END; t++)
					g_fn_dbg_cfg(t, dbg_lvl);
			else
				g_fn_dbg_cfg(dbg_ty, dbg_lvl);
			printf("mtk_gps_sys_debug_config(type=%d, level=%d) done\n",
			       dbg_ty, dbg_lvl);
		} else {
			printf("mtk_gps_sys_debug_config unavailable (lvl=%d)\n",
			       dbg_lvl);
		}
		pthread_create(&dbg_thread_id, NULL, dbg_thread, NULL);
		fflush(stdout);
	}

	printf("mtk_gps_mnl_run(cfg, cfg) ...\n");
	fflush(stdout);
	rc = lib_mnl_run(&init_cfg, &driver_cfg);
	printf("mtk_gps_mnl_run -> %d (%s)\n", rc,
	       rc == (int)MNL_INIT_SUCCESS ? "MNL_INIT_SUCCESS" : "FAIL");

	/* replay the mnld-side set_param() commands (MNL_SETPARAM), if requested */
	{
		typedef INT32 (*setp_t)(int, const void *);
		setp_t fn_setp = (setp_t)(void *)dlsym(lib, "mtk_gps_set_param");

		if (fn_setp && getenv("MNL_SETPARAM"))
			pthread_create(&setparam_thread_id, NULL, setparam_thread,
				       (void *)fn_setp);
	}
	fflush(stdout);

	/* --- run ----------------------------------------------------------- */
	{
		double t_start = now_s();
		double t_next = t_start + 5.0;

		while (now_s() - t_start < runtime) {
			struct pollfd pfd[2];
			int nfds = 0, k, ready;
			char buf[512];
			ssize_t n;

			if (nmea_master >= 0) {
				pfd[nfds].fd = nmea_master;
				pfd[nfds].events = POLLIN;
				nfds++;
			}
			if (nmeain_master >= 0) {
				pfd[nfds].fd = nmeain_master;
				pfd[nfds].events = POLLIN;
				nfds++;
			}

			ready = poll(pfd, nfds, 250);
			for (k = 0; k < nfds && ready > 0; k++) {
				if (!(pfd[k].revents & POLLIN))
					continue;
				n = read(pfd[k].fd, buf, sizeof(buf) - 1);
				if (n <= 0)
					continue;
				buf[n] = '\0';
				printf("%s %s",
				       pfd[k].fd == nmea_master ? "NMEA-PORT" : "NMEAIN-PORT",
				       buf);
				fflush(stdout);
			}

			/* A poll()ed pty can report HUP/ERR forever; that must not turn
			 * this loop into a busy spin that ends the session early. */
			if (now_s() >= t_next) {
				printf("HEARTBEAT t=%.0fs nmea_lines=%u nmea_bytes=%u fix=%u\n",
				       now_s() - t_start, g_nmea_lines, g_nmea_bytes,
				       g_fix_ready);
				fflush(stdout);
				t_next += 5.0;
			}

			if (g_fix_ready && g_nmea_lines)
				break;
		}
	}

	printf("RESULT nmea_bytes=%u nmea_lines=%u fix_ready=%u\n",
	       g_nmea_bytes, g_nmea_lines, g_fix_ready);

	/*
	 * Do not call mtk_gps_mnl_stop(): the library's shutdown path spins
	 * forever on bionic pthread_kill() semantics glibc does not reproduce
	 * it prints "ThreadKill fail(Invalid argument)" over and over and never
	 * returns.  Exiting closes the DSP fd, which is what powers the GNSS
	 * block off again in the kernel driver.
	 */
	(void)lib_mnl_stop;

	close(nmea_master);
	close(nmeain_master);
	printf("STATE=mnld-lite-done nmea_lines=%u bytes=%u fix=%u\n",
	       g_nmea_lines, g_nmea_bytes, g_fix_ready);
	fflush(stdout);
	_exit(g_nmea_lines ? 0 : 2);
}
