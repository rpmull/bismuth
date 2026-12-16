#ifndef _MC_THREADS_H
#define _MC_THREADS_H
/* C11 threads on the bundled pthreads. */
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <time.h>
typedef pthread_t thrd_t;
typedef pthread_mutex_t mtx_t;
typedef pthread_cond_t cnd_t;
typedef pthread_key_t tss_t;
typedef pthread_once_t once_flag;
typedef int (*thrd_start_t)(void *);
typedef void (*tss_dtor_t)(void *);
enum { thrd_success = 0, thrd_nomem = 1, thrd_timedout = 2, thrd_busy = 3, thrd_error = 4 };
enum { mtx_plain = 0, mtx_recursive = 1, mtx_timed = 2 };
#define ONCE_FLAG_INIT PTHREAD_ONCE_INIT
#define TSS_DTOR_ITERATIONS 4
#ifndef thread_local
#define thread_local _Thread_local
#endif
struct __mc_thrd_start { thrd_start_t fn; void *arg; };
static void *__mc_thrd_run(void *p) {
    struct __mc_thrd_start s = *(struct __mc_thrd_start *)p;
    free(p);
    return (void *)(intptr_t)s.fn(s.arg);
}
static inline int thrd_create(thrd_t *t, thrd_start_t fn, void *arg) {
    struct __mc_thrd_start *s = (struct __mc_thrd_start *)malloc(sizeof(struct __mc_thrd_start));
    if (!s) return thrd_nomem;
    s->fn = fn;
    s->arg = arg;
    if (pthread_create(t, 0, __mc_thrd_run, s) != 0) { free(s); return thrd_error; }
    return thrd_success;
}
static inline int thrd_join(thrd_t t, int *res) {
    void *r = 0;
    if (pthread_join(t, &r) != 0) return thrd_error;
    if (res) *res = (int)(intptr_t)r;
    return thrd_success;
}
static inline int thrd_detach(thrd_t t) { return pthread_detach(t) == 0 ? thrd_success : thrd_error; }
static inline thrd_t thrd_current(void) { return pthread_self(); }
static inline int thrd_equal(thrd_t a, thrd_t b) { return pthread_equal(a, b); }
static inline void thrd_yield(void) { sched_yield(); }
static inline int thrd_sleep(const struct timespec *d, struct timespec *rem) { return nanosleep(d, rem) == 0 ? 0 : -1; }
static inline void thrd_exit(int r) { pthread_exit((void *)(intptr_t)r); }
static inline int mtx_init(mtx_t *m, int type) {
    pthread_mutexattr_t a;
    pthread_mutexattr_init(&a);
    pthread_mutexattr_settype(&a, (type & mtx_recursive) ? PTHREAD_MUTEX_RECURSIVE : PTHREAD_MUTEX_NORMAL);
    int r = pthread_mutex_init(m, &a);
    pthread_mutexattr_destroy(&a);
    return r == 0 ? thrd_success : thrd_error;
}
static inline void mtx_destroy(mtx_t *m) { pthread_mutex_destroy(m); }
static inline int mtx_lock(mtx_t *m) { return pthread_mutex_lock(m) == 0 ? thrd_success : thrd_error; }
static inline int mtx_trylock(mtx_t *m) { return pthread_mutex_trylock(m) == 0 ? thrd_success : thrd_busy; }
static inline int mtx_timedlock(mtx_t *m, const struct timespec *ts) {
    int r = pthread_mutex_timedlock(m, ts);
    return r == 0 ? thrd_success : (r == 110 ? thrd_timedout : thrd_error);
}
static inline int mtx_unlock(mtx_t *m) { return pthread_mutex_unlock(m) == 0 ? thrd_success : thrd_error; }
static inline int cnd_init(cnd_t *c) { return pthread_cond_init(c, 0) == 0 ? thrd_success : thrd_error; }
static inline void cnd_destroy(cnd_t *c) { pthread_cond_destroy(c); }
static inline int cnd_signal(cnd_t *c) { return pthread_cond_signal(c) == 0 ? thrd_success : thrd_error; }
static inline int cnd_broadcast(cnd_t *c) { return pthread_cond_broadcast(c) == 0 ? thrd_success : thrd_error; }
static inline int cnd_wait(cnd_t *c, mtx_t *m) { return pthread_cond_wait(c, m) == 0 ? thrd_success : thrd_error; }
static inline int cnd_timedwait(cnd_t *c, mtx_t *m, const struct timespec *ts) {
    int r = pthread_cond_timedwait(c, m, ts);
    return r == 0 ? thrd_success : (r == 110 ? thrd_timedout : thrd_error);
}
static inline int tss_create(tss_t *k, tss_dtor_t dtor) { return pthread_key_create(k, dtor) == 0 ? thrd_success : thrd_error; }
static inline void tss_delete(tss_t k) { pthread_key_delete(k); }
static inline void *tss_get(tss_t k) { return pthread_getspecific(k); }
static inline int tss_set(tss_t k, void *v) { return pthread_setspecific(k, v) == 0 ? thrd_success : thrd_error; }
static inline void call_once(once_flag *f, void (*fn)(void)) { pthread_once(f, fn); }
#endif
