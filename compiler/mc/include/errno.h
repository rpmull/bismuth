#ifndef _MC_ERRNO_H
#define _MC_ERRNO_H
int *__mc_errno(void);
#define errno (*__mc_errno())
#define EPERM 1
#define ENOENT 2
#define EINTR 4
#define EIO 5
#define EBADF 9
#define EAGAIN 11
#define ENOMEM 12
#define EACCES 13
#define EEXIST 17
#define EINVAL 22
#define ERANGE 34
#define ETIMEDOUT 110
#endif
