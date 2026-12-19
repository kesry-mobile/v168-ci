/* bttrace.c -- LD_PRELOAD shim that names the libmnl.so code that talks to the
 * GNSS port.
 *
 * Static analysis of the stripped 2 MB .so hit a wall (the message strings are
 * not referenced by absolute address and the frame builder is reached through
 * function-pointer tables), so this shim does it dynamically instead: it
 * interposes read(2)/write(2), notices MNL frames (AA F0 .. AA 0F), and scans
 * the stack for words inside libmnl.so's .text.  Every such word is a return
 * address, i.e. a call site, printed as an offset from the library's base.
 *
 *   arm-linux-gnueabihf-gcc -shared -fPIC -O1 -o libbttrace.so bttrace.c -ldl
 *   SIM_PRELOAD=/root/libbttrace.so:/root/libbionicshim.so python3 dsp-fifo.py
 *
 * Env: BT_MAX (how many events to print, default 40), BT_STACK (words to scan).
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define TEXT_OFF 0x4a28UL	/* .text vaddr/offset in libmnl.so */
#define TEXT_END 0xb66ecUL	/* .text end */

static ssize_t (*real_read)(int, void *, size_t);
static ssize_t (*real_write)(int, const void *, size_t);
static unsigned long g_base;
static int g_have_base, g_events, g_max = 40, g_stack = 384;


/* The library's own receive entry point is exported, so it can be interposed:
 * if the firmware's answer never shows up here, the receive path is dropping it

/* The boot state machine (function at 0x521c) reads its "MNL state" through a
 * GOT slot:  ldr.w r8,[pc,#964] ; add r8,pc ; ldr.w r7,[r8,r2]  with the slot
 * offsets taken from the literals at 0x55e8/0x55ec/0x55f0.  Resolving those
 * gives the live state word, which is what the boot waits on (success is
 * state == 0, the dispatcher drops frames while state is 2 or 3). */
static unsigned long g_gt_r8, g_gt_r2, g_gt_r0;
static int g_slots_ok;

static void resolve_slots(void)
{
	unsigned int v8, v2, v0;

	if (g_slots_ok || !g_have_base)
		return;
	v8 = *(unsigned int *)(g_base + 0x55e8);
	v2 = *(unsigned int *)(g_base + 0x55ec);
	v0 = *(unsigned int *)(g_base + 0x55f0);
	g_gt_r8 = (unsigned long)v8 + 0x522e;	/* add r8, pc at 0x522a */
	g_gt_r2 = v2;
	g_gt_r0 = v0;
	g_slots_ok = 1;
	fprintf(stderr, "bttrace: slots r8=+0x%lx off2=+0x%lx off0=+0x%lx\n",
		g_gt_r8, g_gt_r2, g_gt_r0);
}

static void print_state(const char *when)
{
	unsigned long s1, s2;

	resolve_slots();
	if (!g_slots_ok)
		return;
	s1 = *(unsigned long *)(g_base + g_gt_r8 + g_gt_r2);
	s2 = *(unsigned long *)(g_base + g_gt_r8 + g_gt_r0);
	fprintf(stderr, "bttrace: STATE after %-22s a=%04x b=%04x\n", when,
		s1 ? *(unsigned short *)s1 : 0,
		s2 ? *(unsigned short *)s2 : 0);
}
static void find_base(void)
{
	FILE *f = fopen("/proc/self/maps", "r");
	char line[512], path[384], perms[8];
	unsigned long lo, hi, off;

	if (!f || g_have_base)
		return;
	while (fgets(line, sizeof(line), f)) {
		path[0] = 0;
		if (sscanf(line, "%lx-%lx %7s %lx %*s %*s %383s", &lo, &hi, perms,
			   &off, path) < 5)
			continue;
		if (!strstr(path, "libmnl.so"))
			continue;
		/* the first mapping is the load base */
		g_base = lo - off;
		g_have_base = 1;
		fprintf(stderr, "bttrace: libmnl base=%lx (map %lx-%lx off=%lx)\n",
			g_base, lo, hi, off);
		break;
	}
	fclose(f);
	s1 = *(unsigned long *)(g_base + g_gt_r8 + g_gt_r2);
	s2 = *(unsigned long *)(g_base + g_gt_r8 + g_gt_r0);
	fprintf(stderr, "bttrace: STATE after %-22s slotA=%08lx slotB=%08lx", when,
		s1, s2);
	/* only dereference when the slot really holds a pointer */
	if (s1 >= 0x40000000UL && s1 < 0x60000000UL)
		fprintf(stderr, " A=%04x", *(unsigned short *)s1);
	if (s2 >= 0x40000000UL && s2 < 0x60000000UL)
		fprintf(stderr, " B=%04x", *(unsigned short *)s2);
	fprintf(stderr, "\n");

static void dump_stack(const char *what, int fd, size_t n)
{
	unsigned long *sp = (unsigned long *)__builtin_frame_address(0);
	int i, printed = 0;

	fprintf(stderr, "bttrace: %s fd=%d n=%zu  chain:", what, fd, n);
	for (i = 0; i < g_stack; i++) {
		unsigned long v = sp[i], a;
		char mark;

		/* Thumb return addresses have bit0 set */
		a = (v & 1UL) ? v - 1 : v;
		if (a < g_base + TEXT_OFF || a >= g_base + TEXT_END)
			continue;
		mark = (v & 1UL) ? 't' : '.';
		fprintf(stderr, " +0x%lx%c", a - g_base, mark);
		if (++printed >= 12)
			break;
	}
	fprintf(stderr, "\n");
}

ssize_t write(int fd, const void *buf, size_t n)
{
	if (!real_write)
		real_write = dlsym(RTLD_NEXT, "write");
	if (!g_have_base)
		find_base();
	if (g_events < g_max && buf && n >= 6 &&
	    ((const unsigned char *)buf)[0] == 0xaa &&
	    ((const unsigned char *)buf)[1] == 0xf0) {
		const unsigned char *p = buf;

		g_events++;
		fprintf(stderr, "bttrace: HOST->DSP %zu bytes type=%02x%02x cap=%02x%02x\n",
			n, p[4], p[5], n > 7 ? p[7] : 0, n > 6 ? p[6] : 0);
		dump_stack("write", fd, n);
	}
	print_state("write");
	return real_write(fd, buf, n);
}

ssize_t read(int fd, void *buf, size_t n)
{
	ssize_t r;

	if (!real_read)
		real_read = dlsym(RTLD_NEXT, "read");
	if (!g_have_base)
		find_base();
	r = real_read(fd, buf, n);
	if (r > 0 && g_events < g_max && buf &&
	    ((const unsigned char *)buf)[0] == 0xaa &&
	    ((const unsigned char *)buf)[1] == 0xf0) {
		g_events++;
		fprintf(stderr, "bttrace: DSP->HOST %zd bytes\n", r);
		dump_stack("read", fd, (size_t)r);
	}
	print_state("read");
	return r;
}
