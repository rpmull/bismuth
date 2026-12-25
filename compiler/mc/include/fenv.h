#ifndef _MC_FENV_H
#define _MC_FENV_H
#define FE_TONEAREST 0
#define FE_DOWNWARD 0x400
#define FE_UPWARD 0x800
#define FE_TOWARDZERO 0xc00
int fesetround(int mode);
int fegetround(void);
/* floating-point exceptions never trap, and nothing records them: the
   environment is empty */
typedef struct { int __mc_unused; } fenv_t;
typedef int fexcept_t;
#define FE_INVALID 1
#define FE_DIVBYZERO 4
#define FE_OVERFLOW 8
#define FE_UNDERFLOW 16
#define FE_INEXACT 32
#define FE_ALL_EXCEPT 61
#define FE_DFL_ENV ((const fenv_t *)0)
static inline int fegetenv(fenv_t *e) { e->__mc_unused = 0; return 0; }
static inline int fesetenv(const fenv_t *e) { (void)e; return 0; }
static inline int feholdexcept(fenv_t *e) { e->__mc_unused = 0; return 0; }
static inline int feupdateenv(const fenv_t *e) { (void)e; return 0; }
static inline int feclearexcept(int x) { (void)x; return 0; }
static inline int fetestexcept(int x) { (void)x; return 0; }
#endif
