#ifndef _MC_SYS_SYSCALL_H
#define _MC_SYS_SYSCALL_H
/* Linux x86-64 numbers, for code that names them; syscall() itself
 * fails with ENOSYS. */
#define SYS_getpid 39
#define SYS_gettid 186
#define SYS_futex 202
#define SYS_kcmp 312
#define SYS_getrandom 318
#define SYS_memfd_create 319
#define __NR_gettid SYS_gettid
#define __NR_futex SYS_futex
#define __NR_kcmp SYS_kcmp
long syscall(long n, ...);
#endif
