#ifndef _MC_SYS_FILE_H
#define _MC_SYS_FILE_H
/* flock is a no-op: one process holds every file here. */
#include <fcntl.h>
#define LOCK_SH 1
#define LOCK_EX 2
#define LOCK_NB 4
#define LOCK_UN 8
static inline int flock(int fd, int op) { (void)fd; (void)op; return 0; }
#endif
