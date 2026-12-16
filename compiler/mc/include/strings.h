#ifndef _MC_STRINGS_H
#define _MC_STRINGS_H
#include <stddef.h>
static inline int __mc_lower(int c) { return c >= 'A' && c <= 'Z' ? c + 32 : c; }
static inline int strcasecmp(const char *a, const char *b) {
    for (;; a++, b++) {
        int x = __mc_lower((unsigned char)*a), y = __mc_lower((unsigned char)*b);
        if (x != y || x == 0) return x - y;
    }
}
static inline int strncasecmp(const char *a, const char *b, size_t n) {
    for (; n > 0; n--, a++, b++) {
        int x = __mc_lower((unsigned char)*a), y = __mc_lower((unsigned char)*b);
        if (x != y || x == 0) return x - y;
    }
    return 0;
}
static inline int ffs(int x) { return __builtin_ffs(x); }
static inline void bzero(void *p, size_t n) { __builtin_memset(p, 0, n); }
#endif
