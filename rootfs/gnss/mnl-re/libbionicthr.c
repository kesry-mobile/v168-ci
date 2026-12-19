/*
 * libbionicthr -- let a bionic-built library use glibc's pthread primitives.
 *
 * libmnl.so (MTK's closed GNSS navigation library) was compiled against
 * Android's bionic, where
 *
 *     typedef struct { atomic_int state; } pthread_mutex_t;   // 4 bytes
 *     typedef struct { atomic_int state; } pthread_cond_t;    // 4 bytes
 *
 * while glibc's objects are 24 / 48 bytes.  A bionic library on glibc therefore
 * does not merely mis-lock: glibc writes its whole 24-byte object over the
 * library's 4-byte one, so every lock corrupts the 20 bytes that follow it
 * inside the library's own structures (and the heap).  That is what these came
 * from, on the VM and on the phone alike:
 *
 *     Fatal glibc error: pthread_mutex_lock.c:130 (___pthread_mutex_lock):
 *       assertion failed: mutex->__data.__owner == 0
 *     Fatal glibc error: __pthread_mutex_cond_lock: assertion failed:
 *       PTHREAD_MUTEX_TYPE (mutex) == PTHREAD_MUTEX_ERRORCHECK_NP
 *
 * This shim keeps the library's objects at 4 bytes and gives each distinct
 * *address* a real glibc object, so nothing is clobbered.  Keying on the
 * address is correct for the whole process: an object's identity is where it
 * lives, so lock/unlock/signal/init on the same object always reach the same
 * real object.
 *
 * Preload it together with libbionicshim.so:
 *   LD_PRELOAD=/opt/armhf/libbionicthr.so:/opt/armhf/libbionicshim.so
 *
 * build: arm-linux-gnueabihf-gcc -O2 -shared -fPIC -o libbionicthr.so \
 *            libbionicthr.c -ldl
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <string.h>
#include <time.h>

#define NSLOT 1024 /* power of two */

struct mslot {
	void *key;
	pthread_mutex_t m;
};

struct cslot {
	void *key;
	pthread_cond_t c;
};

static struct mslot mtab[NSLOT];
static struct cslot ctab[NSLOT];

static volatile int tab_lock;

static void tab_take(void)
{
	while (__sync_lock_test_and_set(&tab_lock, 1))
		;
}

static void tab_give(void)
{
	__sync_lock_release(&tab_lock);
}

/* All-zero glibc mutexes/conds are valid default (normal) objects. */
static pthread_mutex_t *real_mutex(const void *key)
{
	unsigned h = (unsigned)(((uintptr_t)key >> 4) % NSLOT), i;
	pthread_mutex_t *ret = NULL;

	tab_take();
	for (i = 0; i < NSLOT; i++) {
		struct mslot *s = &mtab[(h + i) % NSLOT];

		if (s->key == key) {
			ret = &s->m;
			break;
		}
		if (!s->key) {
			memset(&s->m, 0, sizeof(s->m));
			s->key = (void *)key;
			ret = &s->m;
			break;
		}
	}
	tab_give();
	return ret;
}

static pthread_cond_t *real_cond(const void *key)
{
	unsigned h = (unsigned)(((uintptr_t)key >> 4) % NSLOT), i;
	pthread_cond_t *ret = NULL;

	tab_take();
	for (i = 0; i < NSLOT; i++) {
		struct cslot *s = &ctab[(h + i) % NSLOT];

		if (s->key == key) {
			ret = &s->c;
			break;
		}
		if (!s->key) {
			memset(&s->c, 0, sizeof(s->c));
			s->key = (void *)key;
			ret = &s->c;
			break;
		}
	}
	tab_give();
	return ret;
}

/* the real, glibc-side entry points (never recurse into ourselves) */
typedef int (*fn_mi)(pthread_mutex_t *, const pthread_mutexattr_t *);
typedef int (*fn_m)(pthread_mutex_t *);
typedef int (*fn_ci)(pthread_cond_t *, const pthread_condattr_t *);
typedef int (*fn_c)(pthread_cond_t *);
typedef int (*fn_cw)(pthread_cond_t *, pthread_mutex_t *);
typedef int (*fn_cwt)(pthread_cond_t *, pthread_mutex_t *, const struct timespec *);

static fn_mi r_mi;
static fn_m r_lock, r_try, r_unlock;
static fn_ci r_ci;
static fn_c r_sig, r_bcast;
static fn_cw r_wait;
static fn_cwt r_timedwait;

static void *sym(void **slot, const char *name)
{
	if (!*slot)
		*slot = dlsym(RTLD_NEXT, name);
	return *slot;
}

int pthread_mutex_init(pthread_mutex_t *m, const pthread_mutexattr_t *a)
{
	(void)sym((void **)&r_mi, "pthread_mutex_init");
	(void)a;
	real_mutex(m);
	return 0;
}

int pthread_mutex_destroy(pthread_mutex_t *m)
{
	(void)m;
	return 0;
}

int pthread_mutex_lock(pthread_mutex_t *m)
{
	sym((void **)&r_lock, "pthread_mutex_lock");
	return r_lock(real_mutex(m));
}

int pthread_mutex_trylock(pthread_mutex_t *m)
{
	sym((void **)&r_try, "pthread_mutex_trylock");
	return r_try(real_mutex(m));
}

int pthread_mutex_unlock(pthread_mutex_t *m)
{
	sym((void **)&r_unlock, "pthread_mutex_unlock");
	return r_unlock(real_mutex(m));
}

int pthread_cond_init(pthread_cond_t *c, const pthread_condattr_t *a)
{
	(void)sym((void **)&r_ci, "pthread_cond_init");
	(void)a;
	real_cond(c);
	return 0;
}

int pthread_cond_destroy(pthread_cond_t *c)
{
	(void)c;
	return 0;
}

int pthread_cond_wait(pthread_cond_t *c, pthread_mutex_t *m)
{
	sym((void **)&r_wait, "pthread_cond_wait");
	return r_wait(real_cond(c), real_mutex(m));
}

int pthread_cond_timedwait(pthread_cond_t *c, pthread_mutex_t *m,
			   const struct timespec *ts)
{
	sym((void **)&r_timedwait, "pthread_cond_timedwait");
	return r_timedwait(real_cond(c), real_mutex(m), ts);
}

int pthread_cond_signal(pthread_cond_t *c)
{
	sym((void **)&r_sig, "pthread_cond_signal");
	return r_sig(real_cond(c));
}

int pthread_cond_broadcast(pthread_cond_t *c)
{
	sym((void **)&r_bcast, "pthread_cond_broadcast");
	return r_bcast(real_cond(c));
}
