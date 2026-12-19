/*
 * hard-math.c -- the hard-float half of the bionic/glibc float-ABI bridge.
 *
 * Only pointers cross the ABI boundary (see math-bridge.h).  The real libm
 * entry points are resolved through an explicit dlopen("libm.so.6") handle:
 * searching the global scope would find libsoftfpmath.so's own wrappers (the
 * bridge is preloaded ahead of libm), which turns into endless mutual
 * recursion between the bridge and this library.
 *
 * Build: arm-linux-gnueabihf-gcc -O2 -fPIC -shared -o libhardmath.so hard-math.c -lm -ldl
 */
#define _GNU_SOURCE
#include "math-bridge.h"

#include <dlfcn.h>

static double (*m_floor)(double);
static double (*m_ceil)(double);
static double (*m_sqrt)(double);
static double (*m_sin)(double);
static double (*m_cos)(double);
static double (*m_tan)(double);
static double (*m_asin)(double);
static double (*m_acos)(double);
static double (*m_atan)(double);
static double (*m_log10)(double);
static double (*m_exp)(double);
static double (*m_pow)(double, double);
static double (*m_fmod)(double, double);
static double (*m_atan2)(double, double);
static double (*m_modf)(double, double *);
static double (*m_strtod)(const char *, char **);

static void *libm_h;
static void *libc_h;

static void *lookup(const char *name)
{
	void *p;

	if (!libm_h) {
		libm_h = dlopen("libm.so.6", RTLD_NOW | RTLD_LOCAL);
		libc_h = dlopen("libc.so.6", RTLD_NOW | RTLD_LOCAL);
	}
	if (libm_h) {
		p = dlsym(libm_h, name);
		if (p)
			return p;
	}
	if (libc_h) {
		p = dlsym(libc_h, name);
		if (p)
			return p;
	}
	return dlsym(RTLD_NEXT, name);
}

static void resolve(void)
{
	if (m_pow)
		return;
	m_floor = lookup("floor");
	m_ceil = lookup("ceil");
	m_sqrt = lookup("sqrt");
	m_sin = lookup("sin");
	m_cos = lookup("cos");
	m_tan = lookup("tan");
	m_asin = lookup("asin");
	m_acos = lookup("acos");
	m_atan = lookup("atan");
	m_log10 = lookup("log10");
	m_exp = lookup("exp");
	m_pow = lookup("pow");
	m_fmod = lookup("fmod");
	m_atan2 = lookup("atan2");
	m_modf = lookup("modf");
	m_strtod = lookup("strtod");
}

void h_math1(int op, const double *a, double *out)
{
	resolve();
	switch (op) {
	case OP_FLOOR: *out = m_floor ? m_floor(*a) : *a;  break;
	case OP_CEIL:  *out = m_ceil  ? m_ceil(*a)  : *a;  break;
	case OP_SQRT:  *out = m_sqrt  ? m_sqrt(*a)  : *a;  break;
	case OP_SIN:   *out = m_sin   ? m_sin(*a)   : 0.0; break;
	case OP_COS:   *out = m_cos   ? m_cos(*a)   : 1.0; break;
	case OP_TAN:   *out = m_tan   ? m_tan(*a)   : 0.0; break;
	case OP_ASIN:  *out = m_asin  ? m_asin(*a)  : 0.0; break;
	case OP_ACOS:  *out = m_acos  ? m_acos(*a)  : 0.0; break;
	case OP_ATAN:  *out = m_atan  ? m_atan(*a)  : 0.0; break;
	case OP_LOG10: *out = m_log10 ? m_log10(*a) : 0.0; break;
	case OP_EXP:   *out = m_exp   ? m_exp(*a)   : 1.0; break;
	default:       *out = 0.0; break;
	}
}

void h_math2(int op, const double *a, const double *b, double *out)
{
	resolve();
	switch (op) {
	case OP_POW:   *out = m_pow   ? m_pow(*a, *b)   : *a;  break;
	case OP_FMOD:  *out = m_fmod  ? m_fmod(*a, *b)  : 0.0; break;
	case OP_ATAN2: *out = m_atan2 ? m_atan2(*a, *b) : 0.0; break;
	default:       *out = 0.0; break;
	}
}

void h_modf(const double *a, double *ip, double *frac)
{
	resolve();
	if (m_modf) {
		*frac = m_modf(*a, ip);
	} else {
		*ip = *a;
		*frac = 0.0;
	}
}

void h_strtod(const char *s, char **end, double *out)
{
	resolve();
	*out = m_strtod ? m_strtod(s, end) : 0.0;
}

int h_probe(int op, const double *a, const double *b, double *out)
{
	resolve();
	switch (op) {
	case OP_POW:
		if (!m_pow)
			return -1;
		*out = m_pow(*a, *b);
		return 0;
	case OP_SIN:
		if (!m_sin)
			return -1;
		*out = m_sin(*a);
		return 0;
	case OP_FMOD:
		if (!m_fmod)
			return -1;
		*out = m_fmod(*a, *b);
		return 0;
	default:
		return -1;
	}
}
