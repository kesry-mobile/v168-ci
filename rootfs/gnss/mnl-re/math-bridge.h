/*
 * math-bridge.h -- ops shared by the hard-float half (libhardmath.so) and the
 * softfp half (libsoftfpmath.so) of the bionic/glibc float-ABI bridge.
 */
#ifndef MATH_BRIDGE_H
#define MATH_BRIDGE_H

enum {
	OP_FLOOR = 1,	/* h_math1 */
	OP_CEIL,
	OP_SQRT,
	OP_SIN,
	OP_COS,
	OP_TAN,
	OP_ASIN,
	OP_ACOS,
	OP_ATAN,
	OP_LOG10,
	OP_EXP,
	OP_POW = 101,	/* h_math2 */
	OP_FMOD,
	OP_ATAN2,
};

/* implemented in libhardmath.so (hard-float); only pointers cross */
void h_math1(int op, const double *a, double *out);
void h_math2(int op, const double *a, const double *b, double *out);
void h_modf(const double *a, double *ip, double *frac);
void h_strtod(const char *s, char **end, double *out);

/* returns 0 when it filled *out, -1 for an unknown op */
int h_probe(int op, const double *a, const double *b, double *out);

#endif
