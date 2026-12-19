/*
 * v168-wmt-init: userspace trigger for MTK SOC connectivity driver init.
 *
 * Mirrors what the vendor 6620_launcher/wmt_loader daemon does on MT6735:
 *   open /dev/wmtdetect
 *   ioctl(GET_SOC_CHIP_ID)            -> read SOC chip id from CONSYS HW
 *   ioctl(SET_CHIP_ID, chipid)        -> mtk_wcn_wmt_set_chipid()
 *   ioctl(DO_MODULE_INIT, chipid)     -> do_connectivity_driver_init()
 *                                      -> mtk_wcn_soc_common_drv_init()
 *                                      -> WMT_init() -> wmt_lib_init()
 *                                      -> wmt_plat_init()
 *                                      -> mtk_wcn_consys_hw_init()
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/ioctl.h>

#define WMT_IOC_MAGIC 'w'
#define COMBO_IOCTL_GET_CHIP_ID      _IOR(WMT_IOC_MAGIC, 0, int)
#define COMBO_IOCTL_SET_CHIP_ID      _IOW(WMT_IOC_MAGIC, 1, int)
#define COMBO_IOCTL_GET_SOC_CHIP_ID  _IOR(WMT_IOC_MAGIC, 3, int)
#define COMBO_IOCTL_DO_MODULE_INIT   _IOR(WMT_IOC_MAGIC, 4, int)
#define COMBO_IOCTL_MODULE_CLEANUP   _IOR(WMT_IOC_MAGIC, 5, int)

#define DEFAULT_CHIPID 0x0321u

int main(int argc, char **argv)
{
	int fd;
	long r;
	unsigned int chipid = DEFAULT_CHIPID;

	fd = open("/dev/wmtdetect", O_RDWR);
	if (fd < 0) {
		fprintf(stderr, "open /dev/wmtdetect: %s\n", strerror(errno));
		return 1;
	}
	printf("wmtdetect opened, fd=%d\n", fd);

	errno = 0;
	r = ioctl(fd, COMBO_IOCTL_GET_SOC_CHIP_ID, 0);
	printf("GET_SOC_CHIP_ID -> %ld (0x%lx) errno=%d (%s)\n",
	       r, r, errno, strerror(errno));
	if (r > 0)
		chipid = (unsigned int)r;
	if (argc > 1)
		chipid = (unsigned int)strtoul(argv[1], NULL, 0);
	printf("using chipid 0x%04x\n", chipid);

	errno = 0;
	r = ioctl(fd, COMBO_IOCTL_SET_CHIP_ID, (unsigned long)chipid);
	printf("SET_CHIP_ID(0x%04x) -> %ld errno=%d (%s)\n",
	       chipid, r, errno, strerror(errno));

	fflush(stdout);
	errno = 0;
	r = ioctl(fd, COMBO_IOCTL_DO_MODULE_INIT, (unsigned long)chipid);
	printf("DO_MODULE_INIT(0x%04x) -> %ld errno=%d (%s)\n",
	       chipid, r, errno, strerror(errno));

	close(fd);
	return 0;
}
