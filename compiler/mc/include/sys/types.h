#ifndef _MC_SYS_TYPES_H
#define _MC_SYS_TYPES_H
#include <stddef.h>
#include <stdint.h>
typedef long off_t;
typedef long off64_t;
typedef int pid_t;
typedef unsigned int uid_t;
typedef unsigned int gid_t;
typedef unsigned int mode_t;
typedef unsigned long dev_t;
typedef unsigned long ino_t;
typedef unsigned long nlink_t;
typedef long blksize_t;
typedef long blkcnt_t;
#ifndef _MC_TIME_T
#define _MC_TIME_T
typedef long time_t;
#endif
#ifndef _MC_CLOCKID_T
#define _MC_CLOCKID_T
typedef int clockid_t;
#endif
typedef long suseconds_t;
typedef unsigned int useconds_t;
typedef unsigned char u_char;
typedef unsigned short u_short;
typedef unsigned int u_int;
typedef unsigned long u_long;
typedef uint8_t u_int8_t;
typedef uint16_t u_int16_t;
typedef uint32_t u_int32_t;
typedef uint64_t u_int64_t;
/* major, minor and makedev, as older glibc gave them here */
#include <sys/sysmacros.h>
#endif
