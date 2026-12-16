#ifndef _MC_TMMINTRIN_H
#define _MC_TMMINTRIN_H
/* SSSE3 in portable C (see xmmintrin.h). */
#include <pmmintrin.h>
static inline __m128i _mm_shuffle_epi8(__m128i a, __m128i b) {
    uint8_t s[16], m[16], d[16];
    memcpy(s, &a, 16);
    memcpy(m, &b, 16);
    for (int i = 0; i < 16; i++) d[i] = (m[i] & 0x80) ? 0 : s[m[i] & 15];
    __m128i r;
    memcpy(&r, d, 16);
    return r;
}
#define __MC_ABS(name, T, U, n) \
    static inline __m128i name(__m128i a) { \
        __MC_LANES(T, n, a, l); \
        U d[n]; \
        for (int i = 0; i < n; i++) d[i] = l[i] < 0 ? (U)0 - (U)l[i] : (U)l[i]; \
        __m128i r; \
        __MC_BACK(d, r); \
        return r; \
    }
__MC_ABS(_mm_abs_epi8, int8_t, uint8_t, 16)
__MC_ABS(_mm_abs_epi16, int16_t, uint16_t, 8)
__MC_ABS(_mm_abs_epi32, int32_t, uint32_t, 4)
#endif
