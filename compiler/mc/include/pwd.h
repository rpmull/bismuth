#ifndef _MC_PWD_H
#define _MC_PWD_H
/* No user database: lookups find nothing. */
#include <stddef.h>
#include <sys/types.h>
struct passwd {
    char *pw_name;
    char *pw_passwd;
    uid_t pw_uid;
    gid_t pw_gid;
    char *pw_gecos;
    char *pw_dir;
    char *pw_shell;
};
static inline struct passwd *getpwuid(uid_t uid) { (void)uid; return NULL; }
static inline struct passwd *getpwnam(const char *name) { (void)name; return NULL; }
static inline int getpwuid_r(uid_t uid, struct passwd *pw, char *buf, size_t n, struct passwd **res) {
    (void)uid; (void)pw; (void)buf; (void)n; *res = NULL; return 0;
}
#endif
