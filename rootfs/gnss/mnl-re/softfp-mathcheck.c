/*
 * softfp-mathcheck.c -- verify the self-contained softfp math against known
 * values.  No libc: results are compared in-process and reported with raw
 * write(2) syscalls, so the same binary runs on the phone and under qemu.
 *
 * Prints "OK" when every value is with 1e-6 of the reference, otherwise a
 * letter per failure (f=floor c=ceil s=sqrt e=exp l=log10
 * p=pow,o=pow-frac	n=sin m=cos t=tan a=atan y=atan2 i=asin q=acos
 * r=fmod d=modf D=strtod) and exits with the failure count.
 */
extern double floor(double), ceil(double), sqrt(double), exp(double);
extern double log10(double), pow(double, double), sin(double), cos(double);
extern double tan(double), atan(double), atan2(double, double), asin(double);
extern double acos(double), fmod(double, double), modf(double, double *);
extern double strtod(const char *, char **);

static void put(const char *s, int n)
{
	register int r0 asm("r0") = 1;
	register int r1 asm("r1") = (int)s;
	register int r2 asm("r2") = n;
	register int r7 asm("r7") = 4;

	__asm__ volatile ("svc #0" :: "r" (r0), "r" (r1), "r" (r2), "r" (r7));
}

static void ex(int code)
{
	register int r0 asm("r0") = code;
	register int r7 asm("r7") = 1;

	__asm__ volatile ("svc #0" :: "r" (r0), "r" (r7));
	for (;;)
		;
}

static int near(double got, double want)
{
	double d = got - want;

	if (d < 0)
		d = -d;
	return d < 1e-6;
}

static int bad;

static void chk(const char *letter, double got, double want)
{
	if (near(got, want))
		return;
	put(letter, 1);
	bad++;
}

void _start(void)
{
	char *end;
	double ip, fr;

	chk("f", floor(2.7), 2.0);
	chk("c", ceil(2.3), 3.0);
	chk("s", sqrt(2.0), 1.4142135623730951);
	chk("e", exp(1.0), 2.718281828459045);
	chk("l", log10(1000.0), 3.0);
	chk("p", pow(2.0, 10.0), 1024.0);
	chk("o", pow(2.0, 0.5), 1.4142135623730951);
	chk("n", sin(1.0), 0.8414709848078965);
	chk("m", cos(1.0), 0.5403023058681398);
	chk("t", tan(0.5), 0.5463024898437905);
	chk("a", atan(1.0), 0.7853981633974483);
	chk("y", atan2(1.0, 2.0), 0.4636476090008061);
	chk("i", asin(0.5), 0.5235987755982989);
	chk("q", acos(0.5), 1.0471975511965979);
	chk("r", fmod(7.5, 2.0), 1.5);

	fr = modf(3.25, &ip);
	chk("d", fr, 0.25);
	chk("D", strtod("2.5", &end), 2.5);
	chk("E", strtod("-12.5e1", &end), -125.0);

	if (!bad)
		put("OK\n", 3);
	else
		put("\n", 1);
	ex(bad);
}
