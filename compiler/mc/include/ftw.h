#ifndef _MC_FTW_H
#define _MC_FTW_H
/* No tree walks yet: ftw and nftw fail with ENOSYS. */
#include <errno.h>
#include <sys/stat.h>
#define FTW_F 0
#define FTW_D 1
#define FTW_DNR 2
#define FTW_NS 3
#define FTW_SL 4
#define FTW_DP 5
#define FTW_SLN 6
#define FTW_PHYS 1
#define FTW_MOUNT 2
#define FTW_CHDIR 4
#define FTW_DEPTH 8
#define FTW_CONTINUE 0
#define FTW_STOP 1
struct FTW { int base; int level; };
static inline int ftw(const char *dir, int (*fn)(const char *, const struct stat *, int), int fds) {
    (void)dir; (void)fn; (void)fds;
    errno = ENOSYS;
    return -1;
}
static inline int nftw(const char *dir, int (*fn)(const char *, const struct stat *, int, struct FTW *), int fds, int flags) {
    (void)dir; (void)fn; (void)fds; (void)flags;
    errno = ENOSYS;
    return -1;
}
#endif
