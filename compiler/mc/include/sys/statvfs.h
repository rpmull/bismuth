#ifndef _MC_SYS_STATVFS_H
#define _MC_SYS_STATVFS_H
/* No file system statistics: statvfs fails with ENOSYS. */
#include <errno.h>
typedef unsigned long fsblkcnt_t;
typedef unsigned long fsfilcnt_t;
struct statvfs {
    unsigned long f_bsize;
    unsigned long f_frsize;
    fsblkcnt_t f_blocks;
    fsblkcnt_t f_bfree;
    fsblkcnt_t f_bavail;
    fsfilcnt_t f_files;
    fsfilcnt_t f_ffree;
    fsfilcnt_t f_favail;
    unsigned long f_fsid;
    unsigned long f_flag;
    unsigned long f_namemax;
    int mc_spare[6];
};
#define ST_RDONLY 1
#define ST_NOSUID 2
static inline int statvfs(const char *path, struct statvfs *buf) { (void)path; (void)buf; errno = ENOSYS; return -1; }
static inline int fstatvfs(int fd, struct statvfs *buf) { (void)fd; (void)buf; errno = ENOSYS; return -1; }
#endif
