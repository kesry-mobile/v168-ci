/*
 * softfp-math.c -- softfp (bionic) replacement for the libm entry points that
 * MTK's closed libmnl.so imports.
 *
 * Why this exists
 * ---------------
 * libmnl.so was built for Android/bionic, i.e. the ARM *softfp* calling
 * convention: a double argument travels in r0:r1 and the double result comes
 * back in r0:r1.  Evidence inside the library (helper 0x2b670, which the boot
 * announce's calibration block is computed with):
 *
 *     vmov d8, r0, r1        ; take the argument from r0:r1
 *     blx  floor@plt         ; call libm
 *     vmov d16, r0, r1       ; take the result from r0:r1
 *
 * The glibc armhf runtime is *hard-float*: arguments and results live in d0.
 * Every libm call the library makes therefore returned garbage - which is why
 * the boot announce carried zeros where the real device carries calibration
 * data, and why the DSP never started its code download.
 *
 * How
 * ---
 * This object is compiled -mfloat-abi=softfp, so its ABI matches bionic, and
 * every function is implemented from scratch with plain double arithmetic
 * (comparisons, +, -, *, /), which works in softfp code.  Nothing here calls
 * libm or any other library, so no double ever crosses a float-ABI boundary and
 * there is no symbol-search recursion (the bridge is preloaded ahead of libm,
 * so `pow()` inside a helper library would resolve back here).
 *
 * Accuracy is more than enough for clock calibration maths (a few ulp for the
 * ranges involved); it is not intended as a general-purpose libm.
 *
 * Build:
 *   arm-linux-gnueabihf-gcc -O2 -fPIC -mfloat-abi=softfp -mfpu=vfpv3-d16 \
 *       -mabi=aapcs -ffreestanding -fno-builtin -fno-stack-protector \
 *       -c softfp-math.c -o softfp-math.o
 *   arm-linux-gnueabihf-gcc -shared -nostdlib -o libsoftfpmath.so softfp-math.o \
 *       -lgcc_s -Wl,-rpath,/opt/armhf
 *   (then patch the ELF flags: ld.so refuses a soft-float-tagged .so in a
 *    hard-float process - see patch-softfp-abi-flag.py)
 */
#define PI	3.14159265358979323846
#define TWOPI	6.28318530717958647692
#define HALFPI	1.57079632679489661923
#define LN2	0.69314718055994530942
#define LOG10E	0.43429448190325182765

/* ---- basics ------------------------------------------------------------ */

double fabs(double a)
{
	return (a < 0.0) ? -a : a;
}

double floor(double a)
{
	long long i = (long long)a;	/* __aeabi_d2lz, libgcc, softfp */
	double t = (double)i;		/* __aeabi_l2d */

	return (t > a) ? t - 1.0 : t;
}

double ceil(double a)
{
	long long i = (long long)a;
	double t = (double)i;

	return (t < a) ? t + 1.0 : t;
}

double fmod(double a, double b)
{
	double q;

	if (b == 0.0)
		return 0.0;
	q = (double)(long long)(a / b);
	return a - q * b;
}

double modf(double a, double *ip)
{
	double t = (double)(long long)a;

	*ip = t;
	return a - t;
}

double sqrt(double a)
{
	double x;
	int i;

	if (!(a > 0.0))
		return 0.0;
	x = a;
	for (i = 0; i < 80; i++) {
		double nx = 0.5 * (x + a / x);

		if (nx == x)
			break;
		x = nx;
	}
	return x;
}

/* ---- exponentials ------------------------------------------------------ */

double exp(double x)
{
	int k;
	double r, t, s;
	int i;

	if (x > 700.0)
		return 1.0e300;
	if (x < -700.0)
		return 0.0;
	k = (int)(x / LN2 + (x < 0.0 ? -0.5 : 0.5));
	r = x - (double)k * LN2;
	t = 1.0;
	s = 1.0;
	for (i = 1; i < 18; i++) {
		t *= r / (double)i;
		s += t;
	}
	while (k > 0) { s *= 2.0; k--; }
	while (k < 0) { s *= 0.5; k++; }
	return s;
}

static double ln(double x)
{
	int e = 0;
	double z, t, s;
	int i;

	if (!(x > 0.0))
		return 0.0;
	while (x >= 1.5) { x *= 0.5; e++; }
	while (x < 0.75) { x *= 2.0; e--; }
	z = (x - 1.0) / (x + 1.0);
	t = z;
	s = 0.0;
	for (i = 1; i < 80; i += 2) {
		s += t / (double)i;
		t *= z * z;
	}
	return 2.0 * s + (double)e * LN2;
}

double log10(double x)
{
	return ln(x) * LOG10E;
}

double pow(double a, double b)
{
	double r = 1.0;
	long long n;
	int neg, i;

	if (a > 0.0)
		return exp(b * ln(a));
	n = (long long)b;
	if ((double)n == b) {		/* integer exponent: exact-ish */
		neg = n < 0;
		if (neg)
			n = -n;
		for (i = 0; i < n && i < 4096; i++)
			r *= a;
		return neg ? 1.0 / r : r;
	}
	return 0.0;
}

/* ---- trigonometry ------------------------------------------------------ */

static double wrap(double x)
{
	while (x > PI)
		x -= TWOPI;
	while (x < -PI)
		x += TWOPI;
	return x;
}

double sin(double x)
{
	double t, s;
	int i;

	x = wrap(x);
	t = x;
	s = x;
	for (i = 1; i < 14; i++) {
		t *= -(x * x) / ((double)(2 * i) * (double)(2 * i + 1));
		s += t;
	}
	return s;
}

double cos(double x)
{
	return sin(x + HALFPI);
}

double tan(double x)
{
	double c = cos(x);

	return (c == 0.0) ? 0.0 : sin(x) / c;
}

double atan(double x)
{
	double y, t, s, r;
	int neg = x < 0.0;
	int i;

	if (neg)
		x = -x;
	/* atan(x) = 2*atan(x / (1 + sqrt(1 + x*x))), applied twice */
	y = x / (1.0 + sqrt(1.0 + x * x));
	y = y / (1.0 + sqrt(1.0 + y * y));
	t = y;
	s = y;
	for (i = 1; i < 40; i++) {
		t *= -(y * y);
		s += t / (double)(2 * i + 1);
	}
	r = 4.0 * s;
	return neg ? -r : r;
}

double atan2(double y, double x)
{
	if (x > 0.0)
		return atan(y / x);
	if (x < 0.0)
		return (y >= 0.0) ? atan(y / x) + PI : atan(y / x) - PI;
	/* x == 0 */
	if (y > 0.0)
		return HALFPI;
	if (y < 0.0)
		return -HALFPI;
	return 0.0;
}

double asin(double x)
{
	if (x >= 1.0)
		return HALFPI;
	if (x <= -1.0)
		return -HALFPI;
	return atan(x / sqrt(1.0 - x * x));
}

double acos(double x)
{
	return HALFPI - asin(x);
}

/* ---- string to double -------------------------------------------------- */

double strtod(const char *s, char **end)
{
	double r = 0.0, frac = 0.1;
	int sign = 1, seen = 0, esign = 1, e = 0;

	while (*s == ' ' || *s == '\t')
		s++;
	if (*s == '-') { sign = -1; s++; } else if (*s == '+') { s++; }
	while (*s >= '0' && *s <= '9') { r = r * 10.0 + (double)(*s - '0'); s++; seen = 1; }
	if (*s == '.') {
		s++;
		while (*s >= '0' && *s <= '9') {
			r += (double)(*s - '0') * frac;
			frac *= 0.1;
			s++;
			seen = 1;
		}
	}
	if (seen && (*s == 'e' || *s == 'E')) {
		const char *save = s;

		s++;
		if (*s == '-') { esign = -1; s++; } else if (*s == '+') { s++; }
		if (*s < '0' || *s > '9') {
			s = save;
		} else {
			while (*s >= '0' && *s <= '9') { e = e * 10 + (*s - '0'); s++; }
			while (e-- > 0)
				r = (esign > 0) ? r * 10.0 : r / 10.0;
		}
	}
	if (end)
		*end = (char *)s;
	return seen ? sign * r : 0.0;
}
