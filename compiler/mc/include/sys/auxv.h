#ifndef _MC_SYS_AUXV_H
#define _MC_SYS_AUXV_H
/* No auxiliary vector: getauxval gives 0 (no CPU features named). */
#define AT_NULL 0
#define AT_PAGESZ 6
#define AT_HWCAP 16
#define AT_HWCAP2 26
static inline unsigned long getauxval(unsigned long type) { return type == AT_PAGESZ ? 4096UL : 0UL; }
#endif
