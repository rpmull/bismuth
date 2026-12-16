#ifndef _MC_MMINTRIN_H
#define _MC_MMINTRIN_H
/* MMX: only the type; the MMX instructions are not given. */
typedef long long __attribute__((vector_size(8))) __m64;
static inline void _mm_empty(void) {}
#endif
