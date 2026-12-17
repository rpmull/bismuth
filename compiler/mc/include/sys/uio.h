#ifndef _MC_SYS_UIO_H
#define _MC_SYS_UIO_H
#include <stddef.h>
#include <sys/types.h>
struct iovec { void *iov_base; size_t iov_len; };
ssize_t write(int fd, const void *buf, size_t n);
ssize_t read(int fd, void *buf, size_t n);
static inline ssize_t writev(int fd, const struct iovec *v, int n) {
    ssize_t t = 0;
    for (int i = 0; i < n; i++) {
        ssize_t k = write(fd, v[i].iov_base, v[i].iov_len);
        if (k < 0) return t > 0 ? t : -1;
        t += k;
        if ((size_t)k < v[i].iov_len) break;
    }
    return t;
}
static inline ssize_t readv(int fd, const struct iovec *v, int n) {
    ssize_t t = 0;
    for (int i = 0; i < n; i++) {
        ssize_t k = read(fd, v[i].iov_base, v[i].iov_len);
        if (k < 0) return t > 0 ? t : -1;
        t += k;
        if ((size_t)k < v[i].iov_len) break;
    }
    return t;
}
#endif
