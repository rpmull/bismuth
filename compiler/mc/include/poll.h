#ifndef _MC_POLL_H
#define _MC_POLL_H
/* No poll yet: it fails with ENOSYS. */
#include <errno.h>
typedef unsigned long nfds_t;
struct pollfd { int fd; short events; short revents; };
#define POLLIN 0x001
#define POLLPRI 0x002
#define POLLOUT 0x004
#define POLLERR 0x008
#define POLLHUP 0x010
#define POLLNVAL 0x020
#define POLLRDNORM 0x040
#define POLLWRNORM 0x100
static inline int poll(struct pollfd *fds, nfds_t n, int timeout) {
    (void)fds; (void)n; (void)timeout;
    errno = ENOSYS;
    return -1;
}
#endif
