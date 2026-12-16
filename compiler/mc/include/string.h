#ifndef _MC_STRING_H
#define _MC_STRING_H
#include <stddef.h>
void *memcpy(void *d, const void *s, size_t n);
void *memmove(void *d, const void *s, size_t n);
void *memset(void *d, int c, size_t n);
int memcmp(const void *a, const void *b, size_t n);
void *memchr(const void *s, int c, size_t n);
size_t strlen(const char *s);
size_t strnlen(const char *s, size_t n);
int strcmp(const char *a, const char *b);
int strncmp(const char *a, const char *b, size_t n);
char *strcpy(char *d, const char *s);
char *strncpy(char *d, const char *s, size_t n);
char *strcat(char *d, const char *s);
char *strncat(char *d, const char *s, size_t n);
char *strchr(const char *s, int c);
char *strrchr(const char *s, int c);
char *strstr(const char *h, const char *n);
char *strdup(const char *s);
size_t strspn(const char *s, const char *a);
size_t strcspn(const char *s, const char *r);
char *strerror(int e);
void *malloc(size_t n);
static inline char *strndup(const char *s, size_t n) {
    size_t k = strnlen(s, n);
    char *p = (char *)malloc(k + 1);
    if (!p) return 0;
    __builtin_memcpy(p, s, k);
    p[k] = 0;
    return p;
}
static inline char *strpbrk(const char *s, const char *a) {
    for (; *s; s++)
        if (strchr(a, *s)) return (char *)s;
    return 0;
}
static inline char *strtok_r(char *s, const char *sep, char **save) {
    if (!s) s = *save;
    if (!s) return 0;
    s += strspn(s, sep);
    if (!*s) {
        *save = s;
        return 0;
    }
    char *e = s + strcspn(s, sep);
    if (*e) *e++ = 0;
    *save = e;
    return s;
}
static inline char *strtok(char *s, const char *sep) {
    static char *save;
    return strtok_r(s, sep, &save);
}
static inline char *strsep(char **sp, const char *sep) {
    char *s = *sp;
    if (!s) return 0;
    char *e = s + strcspn(s, sep);
    if (*e) {
        *e = 0;
        *sp = e + 1;
    } else {
        *sp = 0;
    }
    return s;
}
static inline char *stpcpy(char *d, const char *s) {
    size_t k = strlen(s);
    __builtin_memcpy(d, s, k + 1);
    return d + k;
}
static inline char *stpncpy(char *d, const char *s, size_t n) {
    size_t k = strnlen(s, n);
    __builtin_memcpy(d, s, k);
    __builtin_memset(d + k, 0, n - k);
    return d + k;
}
static inline char *strchrnul(const char *s, int c) {
    while (*s && *s != (char)c) s++;
    return (char *)s;
}
static inline void *mempcpy(void *d, const void *s, size_t n) { return (char *)__builtin_memcpy(d, s, n) + n; }
static inline void *memrchr(const void *p, int c, size_t n) {
    const unsigned char *b = (const unsigned char *)p;
    while (n > 0) {
        n--;
        if (b[n] == (unsigned char)c) return (void *)(b + n);
    }
    return 0;
}
static inline void *memmem(const void *h, size_t hn, const void *nd, size_t nn) {
    const char *a = (const char *)h;
    if (nn == 0) return (void *)a;
    for (size_t i = 0; i + nn <= hn; i++)
        if (__builtin_memcmp(a + i, nd, nn) == 0) return (void *)(a + i);
    return 0;
}
/* glibc's string.h gives strings.h's names too */
#include <strings.h>
#endif
