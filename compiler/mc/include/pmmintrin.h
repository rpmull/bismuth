#ifndef _MC_PMMINTRIN_H
#define _MC_PMMINTRIN_H
/* SSE3 in portable C (see xmmintrin.h). */
#include <emmintrin.h>
#define _MM_DENORMALS_ZERO_MASK 0x0040
#define _MM_DENORMALS_ZERO_ON 0x0040
#define _MM_DENORMALS_ZERO_OFF 0x0000
#define _MM_GET_DENORMALS_ZERO_MODE() (_mm_getcsr() & _MM_DENORMALS_ZERO_MASK)
#define _MM_SET_DENORMALS_ZERO_MODE(m) _mm_setcsr((_mm_getcsr() & ~_MM_DENORMALS_ZERO_MASK) | (m))
static inline __m128 _mm_hadd_ps(__m128 a, __m128 b) { __m128 r = {a[0] + a[1], a[2] + a[3], b[0] + b[1], b[2] + b[3]}; return r; }
static inline __m128d _mm_hadd_pd(__m128d a, __m128d b) { __m128d r = {a[0] + a[1], b[0] + b[1]}; return r; }
static inline __m128 _mm_movehdup_ps(__m128 a) { __m128 r = {a[1], a[1], a[3], a[3]}; return r; }
static inline __m128 _mm_moveldup_ps(__m128 a) { __m128 r = {a[0], a[0], a[2], a[2]}; return r; }
static inline __m128i _mm_lddqu_si128(const void *p) { return _mm_loadu_si128(p); }
#endif
