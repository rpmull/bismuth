#ifndef _MC_SYS_SYSMACROS_H
#define _MC_SYS_SYSMACROS_H
/* glibc's encoding of device numbers */
#define major(d) ((unsigned int)((((d) >> 32) & 0xfffff000u) | (((d) >> 8) & 0xfffu)))
#define minor(d) ((unsigned int)((((d) >> 12) & 0xffffff00u) | ((d) & 0xffu)))
#define makedev(ma, mi) ((((unsigned long)(ma) & 0xfffff000ul) << 32) | (((unsigned long)(ma) & 0xffful) << 8) | \
    (((unsigned long)(mi) & 0xffffff00ul) << 12) | ((unsigned long)(mi) & 0xfful))
#endif
