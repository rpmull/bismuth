#ifndef _MC_DIRENT_H
#define _MC_DIRENT_H
/* Directories on std.io.fs: opendir reads the names at once. d_type is
 * DT_UNKNOWN (ask stat). The structs mirror std.crt's Dir and Dirent. */
#include <sys/types.h>
struct dirent {
    ino_t d_ino;
    off_t d_off;
    unsigned short d_reclen;
    unsigned char d_type;
    char d_name[256];
};
typedef struct __mc_dir {
    char *mc_buf;
    long mc_n;
    long mc_i;
    long mc_at;
    struct dirent mc_ent;
} DIR;
#define DT_UNKNOWN 0
#define DT_FIFO 1
#define DT_CHR 2
#define DT_DIR 4
#define DT_BLK 6
#define DT_REG 8
#define DT_LNK 10
#define DT_SOCK 12
DIR *opendir(const char *path);
DIR *fdopendir(int fd);
struct dirent *readdir(DIR *d);
int closedir(DIR *d);
void rewinddir(DIR *d);
int dirfd(DIR *d);
#endif
