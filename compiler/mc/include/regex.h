#ifndef _MC_REGEX_H
#define _MC_REGEX_H
/* POSIX regular expressions on std.text.regex. regcomp changes the
 * pattern to that syntax; matching is leftmost-first, not POSIX
 * leftmost-longest. Back-references give REG_BADPAT. REG_NOTBOL and
 * REG_NOTEOL are not supported. The values are glibc's. */
#include <stddef.h>
typedef int regoff_t;
typedef struct __mc_regex {
    size_t re_nsub;
    char *mc_pat;
    int mc_cflags;
} regex_t;
typedef struct __mc_regmatch {
    regoff_t rm_so;
    regoff_t rm_eo;
} regmatch_t;
#define REG_EXTENDED 1
#define REG_ICASE 2
#define REG_NEWLINE 4
#define REG_NOSUB 8
#define REG_NOTBOL 1
#define REG_NOTEOL 2
#define REG_STARTEND 4
#define REG_NOERROR 0
#define REG_NOMATCH 1
#define REG_BADPAT 2
#define REG_ECOLLATE 3
#define REG_ECTYPE 4
#define REG_EESCAPE 5
#define REG_ESUBREG 6
#define REG_EBRACK 7
#define REG_EPAREN 8
#define REG_EBRACE 9
#define REG_BADBR 10
#define REG_ERANGE 11
#define REG_ESPACE 12
#define REG_BADRPT 13
#define REG_EEND 14
#define REG_ESIZE 15
#define REG_ERPAREN 16
int regcomp(regex_t *re, const char *pattern, int cflags);
int regexec(const regex_t *re, const char *s, size_t nmatch, regmatch_t *pmatch, int eflags);
void regfree(regex_t *re);
size_t regerror(int code, const regex_t *re, char *buf, size_t size);
#endif
