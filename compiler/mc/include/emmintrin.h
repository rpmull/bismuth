#ifndef _MC_EMMINTRIN_H
#define _MC_EMMINTRIN_H
/* SSE2 intrinsics in portable C (see xmmintrin.h). __m128i holds two
 * 64-bit lanes; the 8-, 16- and 32-bit operations copy its bytes into an
 * array of that lane type, work there, and copy them back. */
#include <xmmintrin.h>

typedef double __attribute__((vector_size(16))) __m128d;
typedef double __attribute__((vector_size(16))) __m128d_u;
typedef long long __attribute__((vector_size(16))) __m128i;
typedef long long __attribute__((vector_size(16))) __m128i_u;
typedef double __attribute__((vector_size(16))) __v2df;
typedef long long __attribute__((vector_size(16))) __v2di;

/* doubles */
static inline __m128d _mm_setzero_pd(void) { __m128d r = {0.0, 0.0}; return r; }
static inline __m128d _mm_set_sd(double a) { __m128d r = {a, 0.0}; return r; }
static inline __m128d _mm_set1_pd(double a) { __m128d r = {a, a}; return r; }
#define _mm_set_pd1 _mm_set1_pd
static inline __m128d _mm_set_pd(double b, double a) { __m128d r = {a, b}; return r; }
static inline __m128d _mm_setr_pd(double a, double b) { __m128d r = {a, b}; return r; }
static inline __m128d _mm_load_sd(const double *p) { __m128d r = {p[0], 0.0}; return r; }
static inline __m128d _mm_loadu_pd(const double *p) { __m128d r = {p[0], p[1]}; return r; }
static inline __m128d _mm_load_pd(const double *p) { return _mm_loadu_pd(p); }
static inline __m128d _mm_load1_pd(const double *p) { return _mm_set1_pd(p[0]); }
static inline void _mm_store_sd(double *p, __m128d a) { p[0] = a[0]; }
static inline void _mm_storeu_pd(double *p, __m128d a) { p[0] = a[0]; p[1] = a[1]; }
static inline void _mm_store_pd(double *p, __m128d a) { _mm_storeu_pd(p, a); }
static inline double _mm_cvtsd_f64(__m128d a) { return a[0]; }

#define __MC_PD2(name, expr) \
    static inline __m128d name(__m128d a, __m128d b) { \
        __m128d r; \
        for (int i = 0; i < 2; i++) { double x = a[i], y = b[i]; r[i] = (expr); } \
        return r; \
    }
#define __MC_SD2(name, expr) \
    static inline __m128d name(__m128d a, __m128d b) { double x = a[0], y = b[0]; a[0] = (expr); return a; }
__MC_PD2(_mm_add_pd, x + y)
__MC_PD2(_mm_sub_pd, x - y)
__MC_PD2(_mm_mul_pd, x * y)
__MC_PD2(_mm_div_pd, x / y)
__MC_PD2(_mm_min_pd, x < y ? x : y)
__MC_PD2(_mm_max_pd, x > y ? x : y)
__MC_SD2(_mm_add_sd, x + y)
__MC_SD2(_mm_sub_sd, x - y)
__MC_SD2(_mm_mul_sd, x * y)
__MC_SD2(_mm_div_sd, x / y)
__MC_SD2(_mm_min_sd, x < y ? x : y)
__MC_SD2(_mm_max_sd, x > y ? x : y)
static inline __m128d _mm_sqrt_pd(__m128d a) { a[0] = sqrt(a[0]); a[1] = sqrt(a[1]); return a; }

static inline int _mm_cvtsd_si32(__m128d a) {
    double r = rint(a[0]);
    return r >= -2147483648.0 && r < 2147483648.0 ? (int)r : (int)0x80000000u;
}
static inline long long _mm_cvtsd_si64(__m128d a) {
    double r = rint(a[0]);
    return r >= -9223372036854775808.0 && r < 9223372036854775808.0 ? (long long)r : (long long)0x8000000000000000ull;
}
#define _mm_cvtsd_si64x _mm_cvtsd_si64
static inline int _mm_cvttsd_si32(__m128d a) {
    double r = a[0];
    return r > -2147483649.0 && r < 2147483648.0 ? (int)r : (int)0x80000000u;
}
static inline long long _mm_cvttsd_si64(__m128d a) {
    double r = a[0];
    return r >= -9223372036854775808.0 && r < 9223372036854775808.0 ? (long long)r : (long long)0x8000000000000000ull;
}
#define _mm_cvttsd_si64x _mm_cvttsd_si64
static inline __m128d _mm_cvtsi32_sd(__m128d a, int b) { a[0] = (double)b; return a; }
static inline __m128d _mm_cvtsi64_sd(__m128d a, long long b) { a[0] = (double)b; return a; }
static inline __m128 _mm_cvtsd_ss(__m128 a, __m128d b) { a[0] = (float)b[0]; return a; }
static inline __m128d _mm_cvtss_sd(__m128d a, __m128 b) { a[0] = (double)b[0]; return a; }

/* integers: lanes */
#define __MC_LANES(T, n, v, arr) T arr[n]; memcpy(arr, &(v), 16)
#define __MC_BACK(arr, r) memcpy(&(r), arr, 16)

static inline __m128i _mm_setzero_si128(void) { __m128i r = {0, 0}; return r; }
static inline __m128i _mm_set_epi64x(long long b, long long a) { __m128i r = {a, b}; return r; }
static inline __m128i _mm_set1_epi64x(long long a) { __m128i r = {a, a}; return r; }
static inline __m128i _mm_set_epi32(int d, int c, int b, int a) {
    int32_t l[4] = {a, b, c, d};
    __m128i r;
    __MC_BACK(l, r);
    return r;
}
static inline __m128i _mm_setr_epi32(int a, int b, int c, int d) { return _mm_set_epi32(d, c, b, a); }
static inline __m128i _mm_set1_epi32(int a) { return _mm_set_epi32(a, a, a, a); }
static inline __m128i _mm_set1_epi16(short a) {
    int16_t l[8];
    for (int i = 0; i < 8; i++) l[i] = a;
    __m128i r;
    __MC_BACK(l, r);
    return r;
}
static inline __m128i _mm_set1_epi8(char a) {
    __m128i r;
    memset(&r, (unsigned char)a, 16);
    return r;
}
static inline __m128i _mm_loadu_si128(const void *p) { __m128i r; memcpy(&r, p, 16); return r; }
static inline __m128i _mm_load_si128(const void *p) { return _mm_loadu_si128(p); }
static inline __m128i _mm_loadl_epi64(const void *p) { __m128i r = {0, 0}; memcpy(&r, p, 8); return r; }
static inline void _mm_storeu_si128(void *p, __m128i a) { memcpy(p, &a, 16); }
static inline void _mm_store_si128(void *p, __m128i a) { memcpy(p, &a, 16); }
static inline void _mm_storel_epi64(void *p, __m128i a) { memcpy(p, &a, 8); }
static inline void _mm_stream_si128(void *p, __m128i a) { memcpy(p, &a, 16); }
static inline void _mm_stream_pd(double *p, __m128d a) { memcpy(p, &a, 16); }
static inline void _mm_stream_si32(int *p, int a) { *p = a; }
static inline void _mm_stream_si64(long long *p, long long a) { *p = a; }
static inline int _mm_cvtsi128_si32(__m128i a) { __MC_LANES(int32_t, 4, a, l); return l[0]; }
static inline long long _mm_cvtsi128_si64(__m128i a) { return a[0]; }
static inline __m128i _mm_cvtsi32_si128(int a) { return _mm_set_epi32(0, 0, 0, a); }
static inline __m128i _mm_cvtsi64_si128(long long a) { __m128i r = {a, 0}; return r; }

#define __MC_EPI2(name, T, n, expr) \
    static inline __m128i name(__m128i a, __m128i b) { \
        __MC_LANES(T, n, a, la); \
        __MC_LANES(T, n, b, lb); \
        T lr[n]; \
        for (int i = 0; i < n; i++) { T x = la[i], y = lb[i]; lr[i] = (T)(expr); } \
        __m128i r; \
        __MC_BACK(lr, r); \
        return r; \
    }
__MC_EPI2(_mm_add_epi8, uint8_t, 16, x + y)
__MC_EPI2(_mm_add_epi16, uint16_t, 8, x + y)
__MC_EPI2(_mm_add_epi32, uint32_t, 4, x + y)
__MC_EPI2(_mm_add_epi64, uint64_t, 2, x + y)
__MC_EPI2(_mm_sub_epi8, uint8_t, 16, x - y)
__MC_EPI2(_mm_sub_epi16, uint16_t, 8, x - y)
__MC_EPI2(_mm_sub_epi32, uint32_t, 4, x - y)
__MC_EPI2(_mm_sub_epi64, uint64_t, 2, x - y)
__MC_EPI2(_mm_mullo_epi16, uint16_t, 8, x * y)
__MC_EPI2(_mm_and_si128, uint64_t, 2, x & y)
__MC_EPI2(_mm_andnot_si128, uint64_t, 2, ~x & y)
__MC_EPI2(_mm_or_si128, uint64_t, 2, x | y)
__MC_EPI2(_mm_xor_si128, uint64_t, 2, x ^ y)
__MC_EPI2(_mm_cmpeq_epi8, uint8_t, 16, x == y ? 0xff : 0)
__MC_EPI2(_mm_cmpeq_epi16, uint16_t, 8, x == y ? 0xffff : 0)
__MC_EPI2(_mm_cmpeq_epi32, uint32_t, 4, x == y ? 0xffffffffu : 0)
__MC_EPI2(_mm_cmpgt_epi8, int8_t, 16, x > y ? -1 : 0)
__MC_EPI2(_mm_cmpgt_epi16, int16_t, 8, x > y ? -1 : 0)
__MC_EPI2(_mm_cmpgt_epi32, int32_t, 4, x > y ? -1 : 0)
__MC_EPI2(_mm_cmplt_epi8, int8_t, 16, x < y ? -1 : 0)
__MC_EPI2(_mm_cmplt_epi16, int16_t, 8, x < y ? -1 : 0)
__MC_EPI2(_mm_cmplt_epi32, int32_t, 4, x < y ? -1 : 0)
__MC_EPI2(_mm_min_epu8, uint8_t, 16, x < y ? x : y)
__MC_EPI2(_mm_max_epu8, uint8_t, 16, x > y ? x : y)
__MC_EPI2(_mm_min_epi16, int16_t, 8, x < y ? x : y)
__MC_EPI2(_mm_max_epi16, int16_t, 8, x > y ? x : y)
__MC_EPI2(_mm_avg_epu8, uint8_t, 16, ((unsigned)x + y + 1) >> 1)
__MC_EPI2(_mm_unpacklo_epi64, uint64_t, 2, i == 0 ? la[0] : lb[0])
__MC_EPI2(_mm_unpackhi_epi64, uint64_t, 2, i == 0 ? la[1] : lb[1])
__MC_EPI2(_mm_unpacklo_epi32, uint32_t, 4, (i & 1) ? lb[i >> 1] : la[i >> 1])
__MC_EPI2(_mm_unpackhi_epi32, uint32_t, 4, (i & 1) ? lb[2 + (i >> 1)] : la[2 + (i >> 1)])
__MC_EPI2(_mm_unpacklo_epi16, uint16_t, 8, (i & 1) ? lb[i >> 1] : la[i >> 1])
__MC_EPI2(_mm_unpackhi_epi16, uint16_t, 8, (i & 1) ? lb[4 + (i >> 1)] : la[4 + (i >> 1)])
__MC_EPI2(_mm_unpacklo_epi8, uint8_t, 16, (i & 1) ? lb[i >> 1] : la[i >> 1])
__MC_EPI2(_mm_unpackhi_epi8, uint8_t, 16, (i & 1) ? lb[8 + (i >> 1)] : la[8 + (i >> 1)])

/* _mm_mul_epu32: the low 32 bits of each 64-bit lane, multiplied to 64 bits */
static inline __m128i _mm_mul_epu32(__m128i a, __m128i b) {
    __MC_LANES(uint64_t, 2, a, la);
    __MC_LANES(uint64_t, 2, b, lb);
    uint64_t lr[2];
    for (int i = 0; i < 2; i++) lr[i] = (la[i] & 0xffffffffu) * (lb[i] & 0xffffffffu);
    __m128i r;
    __MC_BACK(lr, r);
    return r;
}

/* shifts by a count: a count past the lane width gives 0 (or the sign) */
#define __MC_SHIFT(name, T, n, bits, expr) \
    static inline __m128i name(__m128i a, int c) { \
        __MC_LANES(T, n, a, l); \
        for (int i = 0; i < n; i++) { T x = l[i]; l[i] = (T)(expr); } \
        __m128i r; \
        __MC_BACK(l, r); \
        return r; \
    }
__MC_SHIFT(_mm_slli_epi16, uint16_t, 8, 16, (unsigned)c > 15 ? 0 : x << c)
__MC_SHIFT(_mm_slli_epi32, uint32_t, 4, 32, (unsigned)c > 31 ? 0 : x << c)
__MC_SHIFT(_mm_slli_epi64, uint64_t, 2, 64, (unsigned)c > 63 ? 0 : x << c)
__MC_SHIFT(_mm_srli_epi16, uint16_t, 8, 16, (unsigned)c > 15 ? 0 : x >> c)
__MC_SHIFT(_mm_srli_epi32, uint32_t, 4, 32, (unsigned)c > 31 ? 0 : x >> c)
__MC_SHIFT(_mm_srli_epi64, uint64_t, 2, 64, (unsigned)c > 63 ? 0 : x >> c)
__MC_SHIFT(_mm_srai_epi16, int16_t, 8, 16, x >> ((unsigned)c > 15 ? 15 : c))
__MC_SHIFT(_mm_srai_epi32, int32_t, 4, 32, x >> ((unsigned)c > 31 ? 31 : c))

/* byte shifts of the whole register */
static inline __m128i _mm_slli_si128(__m128i a, int n) {
    uint8_t s[16], d[16] = {0};
    memcpy(s, &a, 16);
    if ((unsigned)n < 16) memcpy(d + n, s, 16 - n);
    __m128i r;
    memcpy(&r, d, 16);
    return r;
}
#define _mm_bslli_si128 _mm_slli_si128
static inline __m128i _mm_srli_si128(__m128i a, int n) {
    uint8_t s[16], d[16] = {0};
    memcpy(s, &a, 16);
    if ((unsigned)n < 16) memcpy(d, s + n, 16 - n);
    __m128i r;
    memcpy(&r, d, 16);
    return r;
}
#define _mm_bsrli_si128 _mm_srli_si128

static inline __m128i _mm_shuffle_epi32(__m128i a, int imm) {
    __MC_LANES(uint32_t, 4, a, l);
    uint32_t d[4] = {l[imm & 3], l[(imm >> 2) & 3], l[(imm >> 4) & 3], l[(imm >> 6) & 3]};
    __m128i r;
    __MC_BACK(d, r);
    return r;
}
static inline __m128i _mm_shufflelo_epi16(__m128i a, int imm) {
    __MC_LANES(uint16_t, 8, a, l);
    uint16_t d[8] = {l[imm & 3], l[(imm >> 2) & 3], l[(imm >> 4) & 3], l[(imm >> 6) & 3], l[4], l[5], l[6], l[7]};
    __m128i r;
    __MC_BACK(d, r);
    return r;
}
static inline __m128i _mm_shufflehi_epi16(__m128i a, int imm) {
    __MC_LANES(uint16_t, 8, a, l);
    uint16_t d[8] = {l[0], l[1], l[2], l[3], l[4 + (imm & 3)], l[4 + ((imm >> 2) & 3)], l[4 + ((imm >> 4) & 3)], l[4 + ((imm >> 6) & 3)]};
    __m128i r;
    __MC_BACK(d, r);
    return r;
}
static inline int _mm_movemask_epi8(__m128i a) {
    __MC_LANES(uint8_t, 16, a, l);
    int m = 0;
    for (int i = 0; i < 16; i++) m |= (l[i] >> 7) << i;
    return m;
}
static inline int _mm_movemask_pd(__m128d a) {
    uint64_t u[2];
    memcpy(u, &a, 16);
    return (int)((u[0] >> 63) | ((u[1] >> 63) << 1));
}
static inline int _mm_extract_epi16(__m128i a, int i) { __MC_LANES(uint16_t, 8, a, l); return l[i & 7]; }
static inline __m128i _mm_insert_epi16(__m128i a, int v, int i) {
    __MC_LANES(uint16_t, 8, a, l);
    l[i & 7] = (uint16_t)v;
    __m128i r;
    __MC_BACK(l, r);
    return r;
}

/* conversions between the vector types: the same 16 bytes */
static inline __m128i _mm_castps_si128(__m128 a) { __m128i r; memcpy(&r, &a, 16); return r; }
static inline __m128 _mm_castsi128_ps(__m128i a) { __m128 r; memcpy(&r, &a, 16); return r; }
static inline __m128d _mm_castps_pd(__m128 a) { __m128d r; memcpy(&r, &a, 16); return r; }
static inline __m128 _mm_castpd_ps(__m128d a) { __m128 r; memcpy(&r, &a, 16); return r; }
static inline __m128i _mm_castpd_si128(__m128d a) { __m128i r; memcpy(&r, &a, 16); return r; }
static inline __m128d _mm_castsi128_pd(__m128i a) { __m128d r; memcpy(&r, &a, 16); return r; }
static inline __m128i _mm_cvttps_epi32(__m128 a) {
    int32_t l[4];
    for (int i = 0; i < 4; i++) l[i] = _mm_cvttss_si32(_mm_set_ss(a[i]));
    __m128i r;
    __MC_BACK(l, r);
    return r;
}
static inline __m128i _mm_cvtps_epi32(__m128 a) {
    int32_t l[4];
    for (int i = 0; i < 4; i++) l[i] = _mm_cvtss_si32(_mm_set_ss(a[i]));
    __m128i r;
    __MC_BACK(l, r);
    return r;
}
static inline __m128 _mm_cvtepi32_ps(__m128i a) {
    __MC_LANES(int32_t, 4, a, l);
    __m128 r = {(float)l[0], (float)l[1], (float)l[2], (float)l[3]};
    return r;
}

static inline void _mm_mfence(void) { __builtin_ia32_mfence(); }
static inline void _mm_lfence(void) { __builtin_ia32_lfence(); }
static inline void _mm_clflush(const void *p) { (void)p; __builtin_ia32_clflush(p); }

#endif
