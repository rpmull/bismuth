#ifndef _MC_SIGNAL_H
#define _MC_SIGNAL_H
/* No signals: handlers are accepted and never run, masks are kept per
 * call and do nothing; raise(SIGABRT) aborts. */
#include <stddef.h>
#include <sys/types.h>
#include <time.h>
typedef int sig_atomic_t;
typedef struct { unsigned long __bits[16]; } sigset_t;
typedef void (*sighandler_t)(int);
union sigval { int sival_int; void *sival_ptr; };
typedef struct {
    int si_signo; int si_errno; int si_code; int __pad;
    pid_t si_pid; uid_t si_uid; void *si_addr; int si_status; union sigval si_value;
} siginfo_t;
struct sigaction {
    void (*sa_handler)(int);
    void (*sa_sigaction)(int, siginfo_t *, void *);
    sigset_t sa_mask;
    int sa_flags;
    void (*sa_restorer)(void);
};
typedef struct { void *ss_sp; int ss_flags; size_t ss_size; } stack_t;
#define SIG_DFL ((sighandler_t)0)
#define SIG_IGN ((sighandler_t)1)
#define SIG_ERR ((sighandler_t)-1)
#define SIGHUP 1
#define SIGINT 2
#define SIGQUIT 3
#define SIGILL 4
#define SIGTRAP 5
#define SIGABRT 6
#define SIGBUS 7
#define SIGFPE 8
#define SIGKILL 9
#define SIGUSR1 10
#define SIGSEGV 11
#define SIGUSR2 12
#define SIGPIPE 13
#define SIGALRM 14
#define SIGTERM 15
#define SIGSTKFLT 16
#define SIGCHLD 17
#define SIGCONT 18
#define SIGSTOP 19
#define SIGTSTP 20
#define SIGTTIN 21
#define SIGTTOU 22
#define SIGURG 23
#define SIGXCPU 24
#define SIGXFSZ 25
#define SIGVTALRM 26
#define SIGPROF 27
#define SIGWINCH 28
#define SIGIO 29
#define SIGPOLL SIGIO
#define SIGPWR 30
#define SIGSYS 31
#define NSIG 65
#define SIG_BLOCK 0
#define SIG_UNBLOCK 1
#define SIG_SETMASK 2
#define SA_NOCLDSTOP 1
#define SA_SIGINFO 4
#define SA_ONSTACK 0x08000000
#define SA_RESTART 0x10000000
#define SA_NODEFER 0x40000000
#define SA_RESETHAND 0x80000000
void abort(void);
static inline int sigemptyset(sigset_t *s) { for (int i = 0; i < 16; i++) s->__bits[i] = 0; return 0; }
static inline int sigfillset(sigset_t *s) { for (int i = 0; i < 16; i++) s->__bits[i] = ~0UL; return 0; }
static inline int sigaddset(sigset_t *s, int n) { s->__bits[(n - 1) / 64] |= 1UL << ((n - 1) % 64); return 0; }
static inline int sigdelset(sigset_t *s, int n) { s->__bits[(n - 1) / 64] &= ~(1UL << ((n - 1) % 64)); return 0; }
static inline int sigismember(const sigset_t *s, int n) { return (int)((s->__bits[(n - 1) / 64] >> ((n - 1) % 64)) & 1); }
static inline int sigprocmask(int how, const sigset_t *set, sigset_t *old) {
    (void)how; (void)set;
    if (old) sigemptyset(old);
    return 0;
}
static inline int pthread_sigmask(int how, const sigset_t *set, sigset_t *old) { sigprocmask(how, set, old); return 0; }
static inline int sigaction(int n, const struct sigaction *act, struct sigaction *old) {
    (void)n; (void)act;
    if (old) { old->sa_handler = SIG_DFL; old->sa_sigaction = 0; sigemptyset(&old->sa_mask); old->sa_flags = 0; }
    return 0;
}
static inline sighandler_t signal(int n, sighandler_t h) { (void)n; (void)h; return SIG_DFL; }
static inline int raise(int n) { if (n == SIGABRT) abort(); return 0; }
static inline int kill(pid_t pid, int n) { (void)pid; (void)n; return -1; }
static inline int pthread_kill(unsigned long t, int n) { (void)t; (void)n; return 0; }
static inline int sigaltstack(const stack_t *ss, stack_t *old) { (void)ss; if (old) { old->ss_sp = 0; old->ss_flags = 2; old->ss_size = 0; } return 0; }
#endif
