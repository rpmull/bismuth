#ifndef _MC_SYS_EVENTFD_H
#define _MC_SYS_EVENTFD_H
/* No eventfd yet: it fails with ENOSYS. */
#include <errno.h>
#include <stdint.h>
typedef uint64_t eventfd_t;
#define EFD_SEMAPHORE 1
#define EFD_CLOEXEC 02000000
#define EFD_NONBLOCK 04000
static inline int eventfd(unsigned int v, int flags) { (void)v; (void)flags; errno = ENOSYS; return -1; }
static inline int eventfd_read(int fd, eventfd_t *v) { (void)fd; (void)v; errno = ENOSYS; return -1; }
static inline int eventfd_write(int fd, eventfd_t v) { (void)fd; (void)v; errno = ENOSYS; return -1; }
#endif
