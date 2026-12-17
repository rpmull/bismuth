#ifndef _MC_DLFCN_H
#define _MC_DLFCN_H
/* No dynamic loading: dlopen and dlsym find nothing. */
#define RTLD_LAZY 1
#define RTLD_NOW 2
#define RTLD_NOLOAD 4
#define RTLD_GLOBAL 0x100
#define RTLD_LOCAL 0
#define RTLD_NODELETE 0x1000
#define RTLD_DEFAULT ((void *)0)
#define RTLD_NEXT ((void *)-1)
typedef struct { const char *dli_fname; void *dli_fbase; const char *dli_sname; void *dli_saddr; } Dl_info;
static inline void *dlopen(const char *file, int mode) { (void)file; (void)mode; return 0; }
static inline void *dlsym(void *h, const char *name) { (void)h; (void)name; return 0; }
static inline int dlclose(void *h) { (void)h; return 0; }
static inline char *dlerror(void) { return (char *)"dynamic loading is not supported"; }
static inline int dladdr(const void *addr, Dl_info *info) { (void)addr; (void)info; return 0; }
#endif
