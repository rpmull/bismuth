#ifndef _MC_LIBGEN_H
#define _MC_LIBGEN_H
/* POSIX basename and dirname: both may change path, as POSIX allows. */
static inline char *__mc_trim_slashes(char *p) {
    char *e = p;
    while (*e) e++;
    while (e > p + 1 && e[-1] == '/') *--e = 0;
    return e;
}
static inline char *basename(char *path) {
    if (!path || !*path) return (char *)".";
    char *e = __mc_trim_slashes(path);
    if (e == path + 1 && path[0] == '/') return path;
    char *s = e;
    while (s > path && s[-1] != '/') s--;
    return s;
}
static inline char *dirname(char *path) {
    if (!path || !*path) return (char *)".";
    char *e = __mc_trim_slashes(path);
    char *s = e;
    while (s > path && s[-1] != '/') s--;
    if (s == path) return (char *)".";
    s--;                                 /* the last slash */
    while (s > path && s[-1] == '/') s--;
    if (s == path) s++;                  /* the root stays */
    *s = 0;
    return path;
}
#endif
