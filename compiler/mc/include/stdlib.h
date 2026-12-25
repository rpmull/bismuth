#ifndef _MC_STDLIB_H
#define _MC_STDLIB_H
#include <stddef.h>
#define EXIT_SUCCESS 0
#define EXIT_FAILURE 1
#define RAND_MAX 2147483647
void *malloc(size_t n);
void *alloca(size_t n);
void *calloc(size_t n, size_t size);
void *realloc(void *p, size_t n);
void free(void *p);
void abort(void);
void exit(int status);
int atoi(const char *s);
long atol(const char *s);
long long atoll(const char *s);
long strtol(const char *s, char **end, int base);
long long strtoll(const char *s, char **end, int base);
unsigned long strtoul(const char *s, char **end, int base);
unsigned long long strtoull(const char *s, char **end, int base);
double strtod(const char *s, char **end);
double atof(const char *s);
int abs(int x);
long labs(long x);
long long llabs(long long x);
void qsort(void *base, size_t n, size_t size, int (*cmp)(const void *, const void *));
char *getenv(const char *name);
int rand(void);
void srand(unsigned seed);
int posix_memalign(void **out, size_t align, size_t size);
void *aligned_alloc(size_t align, size_t size);
void *memalign(size_t align, size_t size);
int atexit(void (*fn)(void));
int setenv(const char *name, const char *value, int overwrite);
int unsetenv(const char *name);
char *realpath(const char *path, char *out);
static inline char *secure_getenv(const char *name) { return getenv(name); }
static inline void *bsearch(const void *key, const void *base, size_t n, size_t size,
                            int (*cmp)(const void *, const void *)) {
    size_t lo = 0, hi = n;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        const void *p = (const char *)base + mid * size;
        int c = cmp(key, p);
        if (c == 0) return (void *)p;
        if (c < 0) hi = mid; else lo = mid + 1;
    }
    return 0;
}
/* GNU qsort_r: a merge sort, stable */
static inline void __mc_qsort_r(char *a, char *tmp, size_t n, size_t size,
                                int (*cmp)(const void *, const void *, void *), void *arg) {
    if (n < 2) return;
    size_t m = n / 2;
    __mc_qsort_r(a, tmp, m, size, cmp, arg);
    __mc_qsort_r(a + m * size, tmp, n - m, size, cmp, arg);
    size_t i = 0, j = m, k = 0;
    while (i < m || j < n) {
        int left = j >= n || (i < m && cmp(a + i * size, a + j * size, arg) <= 0);
        __builtin_memcpy(tmp + k * size, a + (left ? i++ : j++) * size, size);
        k++;
    }
    __builtin_memcpy(a, tmp, n * size);
}
static inline void qsort_r(void *base, size_t n, size_t size,
                           int (*cmp)(const void *, const void *, void *), void *arg) {
    if (n < 2) return;
    char *tmp = (char *)malloc(n * size);
    __mc_qsort_r((char *)base, tmp, n, size, cmp, arg);
    free(tmp);
}
/* mkstemp and the others: the Xs get letters from a counter, the pid and
 * the address of the template; the file is made with O_CREAT | O_EXCL */
int open(const char *path, int flags, ...);
int getpid(void);
int *__mc_errno(void);
static inline int mkostemps(char *tmpl, int suffixlen, int flags) {
    static unsigned long seq;
    size_t n = 0;
    while (tmpl[n]) n++;
    if ((size_t)suffixlen + 6 > n) return -1;
    char *x = tmpl + n - suffixlen - 6;
    for (int i = 0; i < 6; i++) {
        if (x[i] != 'X') {
            *__mc_errno() = 22;
            return -1;
        }
    }
    static const char letters[] = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    for (int tries = 0; tries < 1000; tries++) {
        unsigned long v = (++seq) * 2654435761ul ^ ((unsigned long)getpid() << 16) ^ (unsigned long)tmpl;
        for (int i = 0; i < 6; i++) {
            x[i] = letters[v % 62];
            v /= 62;
        }
        int fd = open(tmpl, (flags & ~3) | 2 | 0100 | 0200, 0600);
        if (fd >= 0 || *__mc_errno() != 17) return fd;
    }
    return -1;
}
static inline int mkstemp(char *tmpl) { return mkostemps(tmpl, 0, 0); }
static inline int mkostemp(char *tmpl, int flags) { return mkostemps(tmpl, 0, flags); }
static inline int mkstemps(char *tmpl, int suffixlen) { return mkostemps(tmpl, suffixlen, 0); }
#endif
