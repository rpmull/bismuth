#ifndef _MC_SCHED_H
#define _MC_SCHED_H
#include <stddef.h>
#include <sys/types.h>
struct sched_param { int sched_priority; };
#define SCHED_OTHER 0
#define SCHED_FIFO 1
#define SCHED_RR 2
#define SCHED_BATCH 3
#define SCHED_IDLE 5
#define CPU_SETSIZE 1024
typedef struct { unsigned long __bits[CPU_SETSIZE / 64]; } cpu_set_t;
#define CPU_ZERO(s) __builtin_memset((s), 0, sizeof(cpu_set_t))
#define CPU_ZERO_S(n, s) __builtin_memset((s), 0, (n))
#define CPU_SET(i, s) ((s)->__bits[(i) / 64] |= 1UL << ((i) % 64))
#define CPU_CLR(i, s) ((s)->__bits[(i) / 64] &= ~(1UL << ((i) % 64)))
#define CPU_ISSET(i, s) (((s)->__bits[(i) / 64] >> ((i) % 64)) & 1)
#define CPU_SET_S(i, n, s) CPU_SET(i, s)
#define CPU_ISSET_S(i, n, s) CPU_ISSET(i, s)
#define CPU_COUNT(s) __mc_cpu_count(s)
int sched_yield(void);
int sched_getcpu(void);
long sysconf(int name);
static inline int __mc_cpu_count(const cpu_set_t *s) {
    int n = 0;
    for (int i = 0; i < CPU_SETSIZE / 64; i++) n += __builtin_popcountl(s->__bits[i]);
    return n;
}
/* every CPU the system has, for any pid */
static inline int sched_getaffinity(pid_t pid, size_t n, cpu_set_t *s) {
    long cpus = sysconf(84);
    (void)pid;
    __builtin_memset(s, 0, n);
    for (long i = 0; i < cpus && i < (long)n * 8; i++) s->__bits[i / 64] |= 1UL << (i % 64);
    return 0;
}
static inline int sched_setaffinity(pid_t pid, size_t n, const cpu_set_t *s) { (void)pid; (void)n; (void)s; return 0; }
#endif
