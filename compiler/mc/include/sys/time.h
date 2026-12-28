#ifndef _MC_SYS_TIME_H
#define _MC_SYS_TIME_H
#include <time.h>
struct timeval { time_t tv_sec; long tv_usec; };
int gettimeofday(struct timeval *tv, void *tz);
#include <sys/select.h>
/* file times cannot be set */
static inline int utimes(const char *path, const struct timeval t[2]) { (void)path; (void)t; *__mc_errno() = 38; return -1; }
#endif
