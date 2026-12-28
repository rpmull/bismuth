#ifndef _MC_UNISTD_H
#define _MC_UNISTD_H
/* POSIX calls on std.crt: file descriptors on std.io.fs, the rest on
 * std.os; a call a target cannot make fails with ENOSYS. */
#include <stddef.h>
#include <sys/types.h>
#include <errno.h>
#define STDIN_FILENO 0
#define STDOUT_FILENO 1
#define STDERR_FILENO 2
#ifndef SEEK_SET
#define SEEK_SET 0
#define SEEK_CUR 1
#define SEEK_END 2
#endif
#define F_OK 0
#define X_OK 1
#define W_OK 2
#define R_OK 4
#define _SC_ARG_MAX 0
#define _SC_CLK_TCK 2
#define _SC_NGROUPS_MAX 3
#define _SC_OPEN_MAX 4
#define _SC_PAGESIZE 30
#define _SC_PAGE_SIZE 30
#define _SC_NPROCESSORS_CONF 83
#define _SC_NPROCESSORS_ONLN 84
#define _SC_PHYS_PAGES 85
#define _SC_LINE_MAX 43
#define _SC_IOV_MAX 60
#define _SC_GETGR_R_SIZE_MAX 69
#define _SC_GETPW_R_SIZE_MAX 70
#define _SC_HOST_NAME_MAX 180
#define _SC_LEVEL1_DCACHE_LINESIZE 190
ssize_t read(int fd, void *buf, size_t n);
ssize_t write(int fd, const void *buf, size_t n);
ssize_t pread(int fd, void *buf, size_t n, off_t off);
ssize_t pwrite(int fd, const void *buf, size_t n, off_t off);
int close(int fd);
off_t lseek(int fd, off_t off, int whence);
int dup(int fd);
int dup2(int fd, int to);
int pipe(int fds[2]);
int fsync(int fd);
int fdatasync(int fd);
int ftruncate(int fd, off_t n);
int truncate(const char *path, off_t n);
int isatty(int fd);
int access(const char *path, int mode);
int unlink(const char *path);
int rmdir(const char *path);
int rename(const char *from, const char *to);
int symlink(const char *target, const char *link);
ssize_t readlink(const char *path, char *buf, size_t n);
char *getcwd(char *buf, size_t n);
int chdir(const char *path);
pid_t getpid(void);
pid_t getppid(void);
pid_t gettid(void);
uid_t getuid(void);
uid_t geteuid(void);
gid_t getgid(void);
gid_t getegid(void);
long sysconf(int name);
int getpagesize(void);
unsigned int sleep(unsigned int s);
int usleep(useconds_t us);
long syscall(long n, ...);
int gethostname(char *name, size_t n);
extern char **environ;
_Noreturn void _exit(int status);
/* no processes: fork and the execs fail with ENOSYS */
static inline pid_t fork(void) { errno = ENOSYS; return -1; }
static inline pid_t vfork(void) { errno = ENOSYS; return -1; }
static inline int execve(const char *path, char *const argv[], char *const envp[]) { (void)path; (void)argv; (void)envp; errno = ENOSYS; return -1; }
static inline int execv(const char *path, char *const argv[]) { (void)path; (void)argv; errno = ENOSYS; return -1; }
static inline int execvp(const char *file, char *const argv[]) { (void)file; (void)argv; errno = ENOSYS; return -1; }
static inline int execvpe(const char *file, char *const argv[], char *const envp[]) { (void)file; (void)argv; (void)envp; errno = ENOSYS; return -1; }
/* the user and the group stay what they are */
static inline int setuid(uid_t u) { if (u == getuid()) return 0; errno = EPERM; return -1; }
static inline int setgid(gid_t g) { if (g == getgid()) return 0; errno = EPERM; return -1; }
static inline int chown(const char *path, uid_t u, gid_t g) { (void)path; (void)u; (void)g; errno = ENOSYS; return -1; }
static inline int fchown(int fd, uid_t u, gid_t g) { (void)fd; (void)u; (void)g; errno = ENOSYS; return -1; }
/* unlinkat and the others take AT_FDCWD or an absolute path */
static inline int unlinkat(int dirfd, const char *path, int flags) {
    if (dirfd != -100 && path[0] != '/') {
        errno = ENOSYS;
        return -1;
    }
    return (flags & 0x200) ? rmdir(path) : unlink(path);
}
#endif
