#ifndef _MC_SMMINTRIN_H
#define _MC_SMMINTRIN_H
/* SSE4.1 in portable C (see xmmintrin.h). */
#include <tmmintrin.h>
#define _MM_FROUND_TO_NEAREST_INT 0x00
#define _MM_FROUND_TO_NEG_INF 0x01
#define _MM_FROUND_TO_POS_INF 0x02
#define _MM_FROUND_TO_ZERO 0x03
#define _MM_FROUND_CUR_DIRECTION 0x04
#define _MM_FROUND_RAISE_EXC 0x00
#define _MM_FROUND_NO_EXC 0x08
#define _MM_FROUND_NINT (_MM_FROUND_TO_NEAREST_INT | _MM_FROUND_RAISE_EXC)
#define _MM_FROUND_FLOOR (_MM_FROUND_TO_NEG_INF | _MM_FROUND_RAISE_EXC)
#define _MM_FROUND_CEIL (_MM_FROUND_TO_POS_INF | _MM_FROUND_RAISE_EXC)
#define _MM_FROUND_TRUNC (_MM_FROUND_TO_ZERO | _MM_FROUND_RAISE_EXC)
#define _MM_FROUND_RINT (_MM_FROUND_CUR_DIRECTION | _MM_FROUND_RAISE_EXC)
#define _MM_FROUND_NEARBYINT (_MM_FROUND_CUR_DIRECTION | _MM_FROUND_NO_EXC)
/* the current direction is MXCSR's default, to nearest even */
static inline double __mc_round_mode(double x, int mode) {
    switch (mode & 7) {
    case 1: return floor(x);
    case 2: return ceil(x);
    case 3: return trunc(x);
    default: return rint(x);
    }
}
static inline __m128 _mm_round_ss(__m128 a, __m128 b, int mode) { a[0] = (float)__mc_round_mode(b[0], mode); return a; }
static inline __m128d _mm_round_sd(__m128d a, __m128d b, int mode) { a[0] = __mc_round_mode(b[0], mode); return a; }
static inline __m128 _mm_round_ps(__m128 a, int mode) {
    for (int i = 0; i < 4; i++) a[i] = (float)__mc_round_mode(a[i], mode);
    return a;
}
static inline __m128d _mm_round_pd(__m128d a, int mode) {
    a[0] = __mc_round_mode(a[0], mode);
    a[1] = __mc_round_mode(a[1], mode);
    return a;
}
#define _mm_floor_ps(a) _mm_round_ps((a), _MM_FROUND_FLOOR)
#define _mm_ceil_ps(a) _mm_round_ps((a), _MM_FROUND_CEIL)
#define _mm_floor_pd(a) _mm_round_pd((a), _MM_FROUND_FLOOR)
#define _mm_ceil_pd(a) _mm_round_pd((a), _MM_FROUND_CEIL)
#define _mm_floor_ss(a, b) _mm_round_ss((a), (b), _MM_FROUND_FLOOR)
#define _mm_ceil_ss(a, b) _mm_round_ss((a), (b), _MM_FROUND_CEIL)
#define _mm_floor_sd(a, b) _mm_round_sd((a), (b), _MM_FROUND_FLOOR)
#define _mm_ceil_sd(a, b) _mm_round_sd((a), (b), _MM_FROUND_CEIL)
__MC_EPI2(_mm_mullo_epi32, uint32_t, 4, x * y)
__MC_EPI2(_mm_min_epi32, int32_t, 4, x < y ? x : y)
__MC_EPI2(_mm_max_epi32, int32_t, 4, x > y ? x : y)
__MC_EPI2(_mm_min_epu32, uint32_t, 4, x < y ? x : y)
__MC_EPI2(_mm_max_epu32, uint32_t, 4, x > y ? x : y)
__MC_EPI2(_mm_cmpeq_epi64, uint64_t, 2, x == y ? ~(uint64_t)0 : 0)
static inline int _mm_extract_epi32(__m128i a, int i) { __MC_LANES(int32_t, 4, a, l); return l[i & 3]; }
static inline long long _mm_extract_epi64(__m128i a, int i) { return a[i & 1]; }
static inline int _mm_extract_epi8(__m128i a, int i) { __MC_LANES(uint8_t, 16, a, l); return l[i & 15]; }
static inline int _mm_extract_ps(__m128 a, int i) { return (int)__mc_fbits(a[i & 3]); }
static inline __m128i _mm_insert_epi32(__m128i a, int v, int i) {
    __MC_LANES(int32_t, 4, a, l);
    l[i & 3] = v;
    __m128i r;
    __MC_BACK(l, r);
    return r;
}
static inline int _mm_testz_si128(__m128i a, __m128i b) { return ((a[0] & b[0]) | (a[1] & b[1])) == 0; }
static inline __m128 _mm_blendv_ps(__m128 a, __m128 b, __m128 m) {
    for (int i = 0; i < 4; i++) if (__mc_fbits(m[i]) >> 31) a[i] = b[i];
    return a;
}
static inline __m128i _mm_cvtepu8_epi32(__m128i a) {
    __MC_LANES(uint8_t, 16, a, l);
    return _mm_set_epi32(l[3], l[2], l[1], l[0]);
}
/* a non-temporal load is a load */
static inline __m128i _mm_stream_load_si128(const __m128i *p) { return _mm_load_si128(p); }
#endif
