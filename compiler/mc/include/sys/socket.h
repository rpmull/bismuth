#ifndef _MC_SYS_SOCKET_H
#define _MC_SYS_SOCKET_H
/* No sockets in std.crt yet: every call fails with ENOSYS. The types and
 * macros are Linux's. */
#include <errno.h>
#include <stddef.h>
#include <sys/types.h>
#include <sys/uio.h>
typedef unsigned int socklen_t;
typedef unsigned short sa_family_t;
struct sockaddr { sa_family_t sa_family; char sa_data[14]; };
struct sockaddr_storage { sa_family_t ss_family; char __ss_pad[118]; unsigned long __ss_align; };
struct msghdr {
    void *msg_name; socklen_t msg_namelen; struct iovec *msg_iov; size_t msg_iovlen;
    void *msg_control; size_t msg_controllen; int msg_flags;
};
struct cmsghdr { size_t cmsg_len; int cmsg_level; int cmsg_type; };
#define AF_UNSPEC 0
#define AF_UNIX 1
#define AF_LOCAL AF_UNIX
#define AF_INET 2
#define AF_INET6 10
#define PF_UNIX AF_UNIX
#define SOCK_STREAM 1
#define SOCK_DGRAM 2
#define SOCK_SEQPACKET 5
#define SOCK_NONBLOCK 04000
#define SOCK_CLOEXEC 02000000
#define SOL_SOCKET 1
#define SO_REUSEADDR 2
#define SO_PEERCRED 17
#define SCM_RIGHTS 1
#define MSG_PEEK 2
#define MSG_DONTWAIT 0x40
#define MSG_NOSIGNAL 0x4000
#define MSG_CMSG_CLOEXEC 0x40000000
#define SHUT_RD 0
#define SHUT_WR 1
#define SHUT_RDWR 2
#define CMSG_ALIGN(n) (((n) + sizeof(size_t) - 1) & ~(sizeof(size_t) - 1))
#define CMSG_SPACE(n) (CMSG_ALIGN(n) + CMSG_ALIGN(sizeof(struct cmsghdr)))
#define CMSG_LEN(n) (CMSG_ALIGN(sizeof(struct cmsghdr)) + (n))
#define CMSG_DATA(c) ((unsigned char *)((struct cmsghdr *)(c) + 1))
#define CMSG_FIRSTHDR(m) ((size_t)(m)->msg_controllen >= sizeof(struct cmsghdr) ? (struct cmsghdr *)(m)->msg_control : (struct cmsghdr *)0)
#define CMSG_NXTHDR(m, c) ((struct cmsghdr *)0)
static inline int socket(int d, int t, int p) { (void)d; (void)t; (void)p; errno = ENOSYS; return -1; }
static inline int socketpair(int d, int t, int p, int sv[2]) { (void)d; (void)t; (void)p; (void)sv; errno = ENOSYS; return -1; }
static inline int connect(int fd, const struct sockaddr *a, socklen_t n) { (void)fd; (void)a; (void)n; errno = ENOSYS; return -1; }
static inline int bind(int fd, const struct sockaddr *a, socklen_t n) { (void)fd; (void)a; (void)n; errno = ENOSYS; return -1; }
static inline int listen(int fd, int n) { (void)fd; (void)n; errno = ENOSYS; return -1; }
static inline int accept(int fd, struct sockaddr *a, socklen_t *n) { (void)fd; (void)a; (void)n; errno = ENOSYS; return -1; }
static inline int shutdown(int fd, int how) { (void)fd; (void)how; errno = ENOSYS; return -1; }
static inline ssize_t send(int fd, const void *b, size_t n, int f) { (void)fd; (void)b; (void)n; (void)f; errno = ENOSYS; return -1; }
static inline ssize_t recv(int fd, void *b, size_t n, int f) { (void)fd; (void)b; (void)n; (void)f; errno = ENOSYS; return -1; }
static inline ssize_t sendmsg(int fd, const struct msghdr *m, int f) { (void)fd; (void)m; (void)f; errno = ENOSYS; return -1; }
static inline ssize_t recvmsg(int fd, struct msghdr *m, int f) { (void)fd; (void)m; (void)f; errno = ENOSYS; return -1; }
static inline int getsockopt(int fd, int l, int o, void *v, socklen_t *n) { (void)fd; (void)l; (void)o; (void)v; (void)n; errno = ENOSYS; return -1; }
static inline int setsockopt(int fd, int l, int o, const void *v, socklen_t n) { (void)fd; (void)l; (void)o; (void)v; (void)n; errno = ENOSYS; return -1; }
#endif
