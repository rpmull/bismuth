#ifndef _MC_SYS_MMAN_H
#define _MC_SYS_MMAN_H
/* mmap on std.crt: anonymous mappings are zeroed heap memory; a file
 * mapping is a copy of the file's bytes (MAP_SHARED writes reach the file
 * at msync and munmap). A memfd_create file is this process's own: its
 * MAP_SHARED mappings are all the same memory. */
#include <sys/types.h>
#define PROT_NONE 0
#define PROT_READ 1
#define PROT_WRITE 2
#define PROT_EXEC 4
#define MAP_SHARED 0x01
#define MAP_PRIVATE 0x02
#define MAP_FIXED 0x10
#define MAP_ANONYMOUS 0x20
#define MAP_ANON MAP_ANONYMOUS
#define MAP_NORESERVE 0x4000
#define MAP_POPULATE 0x8000
#define MAP_FAILED ((void *)-1)
#define MS_ASYNC 1
#define MS_INVALIDATE 2
#define MS_SYNC 4
#define MADV_NORMAL 0
#define MADV_RANDOM 1
#define MADV_SEQUENTIAL 2
#define MADV_WILLNEED 3
#define MADV_DONTNEED 4
#define MFD_CLOEXEC 1U
#define MFD_ALLOW_SEALING 2U
void *mmap(void *addr, size_t n, int prot, int flags, int fd, off_t off);
int munmap(void *addr, size_t n);
int mprotect(void *addr, size_t n, int prot);
int madvise(void *addr, size_t n, int advice);
int msync(void *addr, size_t n, int flags);
int memfd_create(const char *name, unsigned int flags);
#endif
