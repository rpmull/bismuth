#ifndef _MC_PTHREAD_H
#define _MC_PTHREAD_H
/* POSIX threads on std.crt: each thread is an OS thread of its own
 * (core.startThreadStack), and mutexes and conditions wait as Bismuth's
 * task locks do. Every object here is ready when zeroed, so the static
 * initializers are all zeros. The structs mirror std.crt's records
 * field by field. */
#include <stddef.h>
#include <sys/types.h>
#include <time.h>
#include <sched.h>
#include <signal.h>
#include <errno.h>
typedef unsigned long pthread_t;
typedef unsigned int pthread_key_t;
typedef int pthread_once_t;
typedef int pthread_spinlock_t;
typedef struct __mc_pthread_attr {
    long mc_stack;
    int mc_detached;
    int mc_pad;
    long mc_rest[5];
} pthread_attr_t;
typedef struct __mc_pthread_mutex {
    long mc_lock;
    long mc_locked;
    void *mc_head;
    void *mc_tail;
    long mc_owner;
    int mc_kind;
    int mc_count;
} pthread_mutex_t;
typedef struct __mc_pthread_mutexattr { int mc_kind; int mc_pad; } pthread_mutexattr_t;
typedef struct __mc_pthread_cond {
    long mc_lock;
    void *mc_head;
    void *mc_tail;
    long mc_clock;
} pthread_cond_t;
typedef struct __mc_pthread_condattr { int mc_clock; int mc_pad; } pthread_condattr_t;
typedef struct __mc_pthread_rwlock {
    pthread_mutex_t mc_m;
    pthread_cond_t mc_c;
    long mc_readers;
    long mc_writer;
    long mc_waiting;
} pthread_rwlock_t;
typedef struct __mc_pthread_rwlockattr { int mc_kind; int mc_pad; } pthread_rwlockattr_t;
#define PTHREAD_MUTEX_NORMAL 0
#define PTHREAD_MUTEX_RECURSIVE 1
#define PTHREAD_MUTEX_ERRORCHECK 2
#define PTHREAD_MUTEX_DEFAULT PTHREAD_MUTEX_NORMAL
#define PTHREAD_MUTEX_RECURSIVE_NP PTHREAD_MUTEX_RECURSIVE
#define PTHREAD_CREATE_JOINABLE 0
#define PTHREAD_CREATE_DETACHED 1
#define PTHREAD_PROCESS_PRIVATE 0
#define PTHREAD_PROCESS_SHARED 1
#define PTHREAD_CANCEL_ENABLE 0
#define PTHREAD_CANCEL_DISABLE 1
#define PTHREAD_CANCEL_DEFERRED 0
#define PTHREAD_CANCEL_ASYNCHRONOUS 1
#define PTHREAD_CANCELED ((void *)-1)
#define PTHREAD_ONCE_INIT 0
#define PTHREAD_KEYS_MAX 1024
#define PTHREAD_STACK_MIN 16384
#define PTHREAD_MUTEX_INITIALIZER { 0 }
#define PTHREAD_RECURSIVE_MUTEX_INITIALIZER_NP { 0, 0, 0, 0, 0, PTHREAD_MUTEX_RECURSIVE, 0 }
#define PTHREAD_COND_INITIALIZER { 0 }
#define PTHREAD_RWLOCK_INITIALIZER { { 0 } }
int pthread_create(pthread_t *t, const pthread_attr_t *attr, void *(*start)(void *), void *arg);
int pthread_join(pthread_t t, void **result);
int pthread_detach(pthread_t t);
void pthread_exit(void *result);
pthread_t pthread_self(void);
int pthread_equal(pthread_t a, pthread_t b);
int pthread_attr_init(pthread_attr_t *a);
int pthread_attr_destroy(pthread_attr_t *a);
int pthread_attr_setstacksize(pthread_attr_t *a, size_t n);
int pthread_attr_getstacksize(const pthread_attr_t *a, size_t *n);
int pthread_attr_setdetachstate(pthread_attr_t *a, int s);
int pthread_attr_getdetachstate(const pthread_attr_t *a, int *s);
int pthread_mutex_init(pthread_mutex_t *m, const pthread_mutexattr_t *attr);
int pthread_mutex_destroy(pthread_mutex_t *m);
int pthread_mutex_lock(pthread_mutex_t *m);
int pthread_mutex_trylock(pthread_mutex_t *m);
int pthread_mutex_timedlock(pthread_mutex_t *m, const struct timespec *abstime);
int pthread_mutex_unlock(pthread_mutex_t *m);
int pthread_mutexattr_init(pthread_mutexattr_t *a);
int pthread_mutexattr_destroy(pthread_mutexattr_t *a);
int pthread_mutexattr_settype(pthread_mutexattr_t *a, int kind);
int pthread_mutexattr_gettype(const pthread_mutexattr_t *a, int *kind);
int pthread_cond_init(pthread_cond_t *c, const pthread_condattr_t *attr);
int pthread_cond_destroy(pthread_cond_t *c);
int pthread_cond_wait(pthread_cond_t *c, pthread_mutex_t *m);
int pthread_cond_timedwait(pthread_cond_t *c, pthread_mutex_t *m, const struct timespec *abstime);
int pthread_cond_signal(pthread_cond_t *c);
int pthread_cond_broadcast(pthread_cond_t *c);
int pthread_condattr_init(pthread_condattr_t *a);
int pthread_condattr_destroy(pthread_condattr_t *a);
int pthread_condattr_setclock(pthread_condattr_t *a, clockid_t clk);
int pthread_rwlock_init(pthread_rwlock_t *l, const pthread_rwlockattr_t *attr);
int pthread_rwlock_destroy(pthread_rwlock_t *l);
int pthread_rwlock_rdlock(pthread_rwlock_t *l);
int pthread_rwlock_tryrdlock(pthread_rwlock_t *l);
int pthread_rwlock_wrlock(pthread_rwlock_t *l);
int pthread_rwlock_trywrlock(pthread_rwlock_t *l);
int pthread_rwlock_unlock(pthread_rwlock_t *l);
int pthread_once(pthread_once_t *once, void (*fn)(void));
int pthread_key_create(pthread_key_t *key, void (*dtor)(void *));
int pthread_key_delete(pthread_key_t key);
void *pthread_getspecific(pthread_key_t key);
int pthread_setspecific(pthread_key_t key, const void *v);
int pthread_spin_init(pthread_spinlock_t *l, int shared);
int pthread_spin_destroy(pthread_spinlock_t *l);
int pthread_spin_lock(pthread_spinlock_t *l);
int pthread_spin_trylock(pthread_spinlock_t *l);
int pthread_spin_unlock(pthread_spinlock_t *l);
typedef struct __mc_pthread_barrier_s {
    pthread_mutex_t mc_m;
    pthread_cond_t mc_c;
    unsigned mc_count;
    unsigned mc_waiting;
    unsigned mc_phase;
} pthread_barrier_t;
typedef struct { int mc_pshared; } pthread_barrierattr_t;
#define PTHREAD_BARRIER_SERIAL_THREAD (-1)
static inline int pthread_barrier_init(pthread_barrier_t *b, const pthread_barrierattr_t *a, unsigned count) {
    (void)a;
    if (count == 0) return 22;
    pthread_mutex_init(&b->mc_m, 0);
    pthread_cond_init(&b->mc_c, 0);
    b->mc_count = count;
    b->mc_waiting = 0;
    b->mc_phase = 0;
    return 0;
}
static inline int pthread_barrier_destroy(pthread_barrier_t *b) { (void)b; return 0; }
static inline int pthread_barrier_wait(pthread_barrier_t *b) {
    pthread_mutex_lock(&b->mc_m);
    unsigned phase = b->mc_phase;
    if (++b->mc_waiting == b->mc_count) {
        b->mc_waiting = 0;
        b->mc_phase++;
        pthread_cond_broadcast(&b->mc_c);
        pthread_mutex_unlock(&b->mc_m);
        return PTHREAD_BARRIER_SERIAL_THREAD;
    }
    while (phase == b->mc_phase) pthread_cond_wait(&b->mc_c, &b->mc_m);
    pthread_mutex_unlock(&b->mc_m);
    return 0;
}
int pthread_setname_np(pthread_t t, const char *name);
int pthread_getname_np(pthread_t t, char *name, size_t n);
int pthread_setcancelstate(int state, int *old);
int pthread_getcpuclockid(pthread_t t, clockid_t *clk);
/* Threads cannot be cancelled: pthread_cancel fails with ENOSYS, so a
 * thread that is to stop must be told some other way. */
static inline int pthread_setcanceltype(int type, int *old) { (void)type; if (old) *old = PTHREAD_CANCEL_DEFERRED; return 0; }
static inline int pthread_cancel(pthread_t t) { (void)t; return ENOSYS; }
static inline void pthread_testcancel(void) {}
/* affinity and priority are kept by no target: as sched_setaffinity */
static inline int pthread_getaffinity_np(pthread_t t, size_t n, cpu_set_t *s) { (void)t; return sched_getaffinity(0, n, s); }
static inline int pthread_setaffinity_np(pthread_t t, size_t n, const cpu_set_t *s) { (void)t; return sched_setaffinity(0, n, s); }
static inline int pthread_setschedparam(pthread_t t, int policy, const struct sched_param *p) { (void)t; (void)policy; (void)p; return 0; }
static inline int pthread_getschedparam(pthread_t t, int *policy, struct sched_param *p) {
    (void)t;
    *policy = SCHED_OTHER;
    p->sched_priority = 0;
    return 0;
}
#endif
