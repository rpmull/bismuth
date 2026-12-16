#ifndef _MC_UTIME_H
#define _MC_UTIME_H
/* File times cannot be set: utime fails with ENOSYS. */
#include <errno.h>
#include <sys/types.h>
struct utimbuf { time_t actime; time_t modtime; };
static inline int utime(const char *path, const struct utimbuf *t) { (void)path; (void)t; errno = ENOSYS; return -1; }
#endif
