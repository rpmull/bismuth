#ifndef _MC_SETJMP_H
#define _MC_SETJMP_H
/* as large as any target's */
typedef long jmp_buf[64];
int _setjmp(jmp_buf env);
_Noreturn void longjmp(jmp_buf env, int val);
#define setjmp(env) _setjmp(env)
#endif
