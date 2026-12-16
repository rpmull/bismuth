#ifndef _MC_SYS_RESOURCE_H
#define _MC_SYS_RESOURCE_H
#include <sys/time.h>
#include <sys/types.h>
typedef unsigned long rlim_t;
struct rlimit { rlim_t rlim_cur; rlim_t rlim_max; };
struct rusage { struct timeval ru_utime; struct timeval ru_stime; long ru_rest[14]; };
#define RLIM_INFINITY (~0UL)
#define RLIMIT_CPU 0
#define RLIMIT_FSIZE 1
#define RLIMIT_DATA 2
#define RLIMIT_STACK 3
#define RLIMIT_CORE 4
#define RLIMIT_NOFILE 7
#define RLIMIT_AS 9
#define RUSAGE_SELF 0
#define RUSAGE_THREAD 1
#define PRIO_PROCESS 0
static inline int getrlimit(int r, struct rlimit *l) {
    l->rlim_cur = r == RLIMIT_NOFILE ? 1024 : (r == RLIMIT_STACK ? 8388608 : RLIM_INFINITY);
    l->rlim_max = r == RLIMIT_NOFILE ? 1024 : RLIM_INFINITY;
    return 0;
}
static inline int setrlimit(int r, const struct rlimit *l) { (void)r; (void)l; return 0; }
static inline int getrusage(int who, struct rusage *u) { (void)who; __builtin_memset(u, 0, sizeof(*u)); return 0; }
static inline int getpriority(int which, unsigned who) { (void)which; (void)who; return 0; }
static inline int setpriority(int which, unsigned who, int prio) { (void)which; (void)who; (void)prio; return 0; }
#endif
