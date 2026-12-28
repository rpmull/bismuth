#ifndef _MC_SYS_SELECT_H
#define _MC_SYS_SELECT_H
/* select with no descriptors sleeps for its timeout; with descriptors it
 * fails with ENOSYS, as poll does. */
#include <errno.h>
#include <time.h>
#include <sys/time.h>
#define FD_SETSIZE 1024
typedef struct { unsigned long fds_bits[FD_SETSIZE / 64]; } fd_set;
#define FD_ZERO(s) do { for (int __i = 0; __i < FD_SETSIZE / 64; __i++) (s)->fds_bits[__i] = 0; } while (0)
#define FD_SET(fd, s) ((void)((s)->fds_bits[(fd) / 64] |= 1UL << ((fd) % 64)))
#define FD_CLR(fd, s) ((void)((s)->fds_bits[(fd) / 64] &= ~(1UL << ((fd) % 64))))
#define FD_ISSET(fd, s) ((int)(((s)->fds_bits[(fd) / 64] >> ((fd) % 64)) & 1))
static inline int select(int n, fd_set *r, fd_set *w, fd_set *x, struct timeval *t) {
    for (int i = 0; i < n && i < FD_SETSIZE; i++) {
        if ((r && FD_ISSET(i, r)) || (w && FD_ISSET(i, w)) || (x && FD_ISSET(i, x))) {
            errno = ENOSYS;
            return -1;
        }
    }
    struct timespec s = { 0, 0 };
    if (t) {
        if (t->tv_sec < 0 || t->tv_usec < 0) {
            errno = EINVAL;
            return -1;
        }
        s.tv_sec = t->tv_sec;
        s.tv_nsec = t->tv_usec * 1000;
        nanosleep(&s, 0);
        return 0;
    }
    for (;;) {
        s.tv_sec = 3600;
        nanosleep(&s, 0);
    }
}
#endif
