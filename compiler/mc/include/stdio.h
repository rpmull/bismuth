#ifndef _MC_STDIO_H
#define _MC_STDIO_H
#include <stddef.h>
#include <stdarg.h>
typedef struct MC_FILE FILE;
extern FILE *stdin;
extern FILE *stdout;
extern FILE *stderr;
#define EOF (-1)
#define BUFSIZ 8192
#define SEEK_SET 0
#define SEEK_CUR 1
#define SEEK_END 2
int printf(const char *fmt, ...);
int fprintf(FILE *f, const char *fmt, ...);
int sprintf(char *buf, const char *fmt, ...);
int snprintf(char *buf, size_t n, const char *fmt, ...);
int vprintf(const char *fmt, va_list ap);
int vfprintf(FILE *f, const char *fmt, va_list ap);
int vsnprintf(char *buf, size_t n, const char *fmt, va_list ap);
int vsprintf(char *buf, const char *fmt, va_list ap);
int putchar(int c);
int puts(const char *s);
int fputc(int c, FILE *f);
int putc(int c, FILE *f);
int fputs(const char *s, FILE *f);
size_t fwrite(const void *p, size_t size, size_t n, FILE *f);
size_t fread(void *p, size_t size, size_t n, FILE *f);
int fflush(FILE *f);
int getchar(void);
int fgetc(FILE *f);
int getc(FILE *f);
FILE *fopen(const char *path, const char *mode);
int fclose(FILE *f);
int fseek(FILE *f, long off, int whence);
long ftell(FILE *f);
int ferror(FILE *f);
int feof(FILE *f);
void clearerr(FILE *f);
void perror(const char *s);
FILE *tmpfile(void);
FILE *fdopen(int fd, const char *mode);
int fileno(FILE *f);
FILE *open_memstream(char **ptr, size_t *size);
int sscanf(const char *s, const char *fmt, ...);
int fscanf(FILE *f, const char *fmt, ...);
int vsscanf(const char *s, const char *fmt, va_list ap);
int vfscanf(FILE *f, const char *fmt, va_list ap);
void *malloc(size_t n);
void *realloc(void *p, size_t n);
int unlink(const char *path);
int rmdir(const char *path);
static inline char *fgets(char *s, int n, FILE *f) {
    int i = 0;
    while (i < n - 1) {
        int c = fgetc(f);
        if (c == EOF) break;
        s[i++] = (char)c;
        if (c == '\n') break;
    }
    if (i == 0 || n <= 0) return 0;
    s[i] = 0;
    return s;
}
static inline ssize_t getdelim(char **line, size_t *cap, int delim, FILE *f) {
    size_t n = 0;
    int c;
    if (!line || !cap) return -1;
    if (!*line || *cap == 0) {
        *cap = 128;
        *line = (char *)realloc(*line, *cap);
        if (!*line) return -1;
    }
    while ((c = fgetc(f)) != EOF) {
        if (n + 2 > *cap) {
            char *p = (char *)realloc(*line, *cap * 2);
            if (!p) return -1;
            *line = p;
            *cap *= 2;
        }
        (*line)[n++] = (char)c;
        if (c == delim) break;
    }
    if (n == 0) return -1;
    (*line)[n] = 0;
    return (ssize_t)n;
}
static inline ssize_t getline(char **line, size_t *cap, FILE *f) { return getdelim(line, cap, '\n', f); }
static inline void rewind(FILE *f) { (void)fseek(f, 0, SEEK_SET); }
static inline int fseeko(FILE *f, long off, int whence) { return fseek(f, off, whence); }
static inline long ftello(FILE *f) { return ftell(f); }
/* no processes: popen fails with ENOSYS and pclose with ECHILD */
extern int *__mc_errno(void);
static inline FILE *popen(const char *cmd, const char *mode) { (void)cmd; (void)mode; *__mc_errno() = 38; return 0; }
static inline int pclose(FILE *f) { (void)f; *__mc_errno() = 10; return -1; }
static inline int remove(const char *path) { return unlink(path) == 0 ? 0 : rmdir(path); }
static inline int vasprintf(char **out, const char *fmt, va_list ap) {
    va_list ap2;
    va_copy(ap2, ap);
    int n = vsnprintf(0, 0, fmt, ap2);
    va_end(ap2);
    char *p = n < 0 ? 0 : (char *)malloc((size_t)n + 1);
    if (!p) {
        *out = 0;
        return -1;
    }
    vsnprintf(p, (size_t)n + 1, fmt, ap);
    *out = p;
    return n;
}
static inline int asprintf(char **out, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int n = vasprintf(out, fmt, ap);
    va_end(ap);
    return n;
}
#endif
