#ifndef _MC_IMMINTRIN_H
#define _MC_IMMINTRIN_H
/* x86 intrinsics in portable C: SSE to SSE4.2 (see xmmintrin.h), and the
 * AVX types without the AVX operations. _xgetbv gives 0, so code that asks
 * finds no AVX state. */
#include <nmmintrin.h>
typedef float __attribute__((vector_size(32))) __m256;
typedef double __attribute__((vector_size(32))) __m256d;
typedef long long __attribute__((vector_size(32))) __m256i;
typedef float __attribute__((vector_size(64))) __m512;
typedef double __attribute__((vector_size(64))) __m512d;
typedef long long __attribute__((vector_size(64))) __m512i;
static inline unsigned long long _xgetbv(unsigned int xcr) { (void)xcr; return 0; }
#define _XCR_XFEATURE_ENABLED_MASK 0
static inline unsigned int _bswap(unsigned int a) { return __builtin_bswap32(a); }
static inline long long _bswap64(long long a) { return (long long)__builtin_bswap64((unsigned long long)a); }
static inline void _mm256_zeroupper(void) {}
#endif
