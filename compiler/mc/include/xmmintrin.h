#ifndef _MC_XMMINTRIN_H
#define _MC_XMMINTRIN_H
/* SSE intrinsics in portable C, for code that takes x86 paths: the vector
 * types are GCC vectors (a struct with one array to c2bi), and each
 * intrinsic works on their elements. The result of each is what the SSE
 * instruction gives, except where noted:
 * - MXCSR is a plain variable: _mm_setcsr keeps the value, but rounding
 *   and flush-to-zero do not change how arithmetic is done.
 * - Conversions round to nearest even (MXCSR's default).
 * - Prefetches do nothing; fences are full fences. */
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <mmintrin.h>

typedef float __attribute__((vector_size(16))) __m128;
typedef float __attribute__((vector_size(16))) __m128_u;
typedef float __attribute__((vector_size(16))) __v4sf;

#define _MM_SHUFFLE(z, y, x, w) (((z) << 6) | ((y) << 4) | ((x) << 2) | (w))

#define _MM_EXCEPT_INVALID 0x0001
#define _MM_EXCEPT_DENORM 0x0002
#define _MM_EXCEPT_DIV_ZERO 0x0004
#define _MM_EXCEPT_OVERFLOW 0x0008
#define _MM_EXCEPT_UNDERFLOW 0x0010
#define _MM_EXCEPT_INEXACT 0x0020
#define _MM_EXCEPT_MASK 0x003f
#define _MM_MASK_INVALID 0x0080
#define _MM_MASK_DENORM 0x0100
#define _MM_MASK_DIV_ZERO 0x0200
#define _MM_MASK_OVERFLOW 0x0400
#define _MM_MASK_UNDERFLOW 0x0800
#define _MM_MASK_INEXACT 0x1000
#define _MM_MASK_MASK 0x1f80
#define _MM_ROUND_NEAREST 0x0000
#define _MM_ROUND_DOWN 0x2000
#define _MM_ROUND_UP 0x4000
#define _MM_ROUND_TOWARD_ZERO 0x6000
#define _MM_ROUND_MASK 0x6000
#define _MM_FLUSH_ZERO_MASK 0x8000
#define _MM_FLUSH_ZERO_ON 0x8000
#define _MM_FLUSH_ZERO_OFF 0x0000

#define _MM_HINT_ET0 7
#define _MM_HINT_ET1 6
#define _MM_HINT_T0 3
#define _MM_HINT_T1 2
#define _MM_HINT_T2 1
#define _MM_HINT_NTA 0

static unsigned int __mc_mxcsr = 0x1f80;
static inline unsigned int _mm_getcsr(void) { return __mc_mxcsr; }
static inline void _mm_setcsr(unsigned int v) { __mc_mxcsr = v; }
#define _MM_GET_EXCEPTION_STATE() (_mm_getcsr() & _MM_EXCEPT_MASK)
#define _MM_GET_EXCEPTION_MASK() (_mm_getcsr() & _MM_MASK_MASK)
#define _MM_GET_ROUNDING_MODE() (_mm_getcsr() & _MM_ROUND_MASK)
#define _MM_GET_FLUSH_ZERO_MODE() (_mm_getcsr() & _MM_FLUSH_ZERO_MASK)
#define _MM_SET_EXCEPTION_STATE(m) _mm_setcsr((_mm_getcsr() & ~_MM_EXCEPT_MASK) | (m))
#define _MM_SET_EXCEPTION_MASK(m) _mm_setcsr((_mm_getcsr() & ~_MM_MASK_MASK) | (m))
#define _MM_SET_ROUNDING_MODE(m) _mm_setcsr((_mm_getcsr() & ~_MM_ROUND_MASK) | (m))
#define _MM_SET_FLUSH_ZERO_MODE(m) _mm_setcsr((_mm_getcsr() & ~_MM_FLUSH_ZERO_MASK) | (m))

/* bits of a float, and back */
static inline uint32_t __mc_fbits(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }
static inline float __mc_bitsf(uint32_t u) { float f; memcpy(&f, &u, 4); return f; }

static inline __m128 _mm_setzero_ps(void) { __m128 r = {0.0f, 0.0f, 0.0f, 0.0f}; return r; }
static inline __m128 _mm_set_ss(float a) { __m128 r = {a, 0.0f, 0.0f, 0.0f}; return r; }
static inline __m128 _mm_set1_ps(float a) { __m128 r = {a, a, a, a}; return r; }
#define _mm_set_ps1 _mm_set1_ps
static inline __m128 _mm_set_ps(float d, float c, float b, float a) { __m128 r = {a, b, c, d}; return r; }
static inline __m128 _mm_setr_ps(float a, float b, float c, float d) { __m128 r = {a, b, c, d}; return r; }
static inline __m128 _mm_load_ss(const float *p) { __m128 r = {p[0], 0.0f, 0.0f, 0.0f}; return r; }
static inline __m128 _mm_load1_ps(const float *p) { return _mm_set1_ps(p[0]); }
#define _mm_load_ps1 _mm_load1_ps
static inline __m128 _mm_loadu_ps(const float *p) { __m128 r = {p[0], p[1], p[2], p[3]}; return r; }
static inline __m128 _mm_load_ps(const float *p) { return _mm_loadu_ps(p); }
static inline __m128 _mm_loadr_ps(const float *p) { __m128 r = {p[3], p[2], p[1], p[0]}; return r; }
static inline void _mm_store_ss(float *p, __m128 a) { p[0] = a[0]; }
static inline void _mm_storeu_ps(float *p, __m128 a) { p[0] = a[0]; p[1] = a[1]; p[2] = a[2]; p[3] = a[3]; }
static inline void _mm_store_ps(float *p, __m128 a) { _mm_storeu_ps(p, a); }
static inline void _mm_stream_ps(float *p, __m128 a) { _mm_storeu_ps(p, a); }
static inline void _mm_store1_ps(float *p, __m128 a) { p[0] = p[1] = p[2] = p[3] = a[0]; }
#define _mm_store_ps1 _mm_store1_ps
static inline void _mm_storer_ps(float *p, __m128 a) { p[0] = a[3]; p[1] = a[2]; p[2] = a[1]; p[3] = a[0]; }
static inline float _mm_cvtss_f32(__m128 a) { return a[0]; }
static inline __m128 _mm_move_ss(__m128 a, __m128 b) { a[0] = b[0]; return a; }

#define __MC_PS2(name, expr) \
    static inline __m128 name(__m128 a, __m128 b) { \
        __m128 r; \
        for (int i = 0; i < 4; i++) { float x = a[i], y = b[i]; r[i] = (expr); } \
        return r; \
    }
#define __MC_SS2(name, expr) \
    static inline __m128 name(__m128 a, __m128 b) { float x = a[0], y = b[0]; a[0] = (expr); return a; }
__MC_PS2(_mm_add_ps, x + y)
__MC_PS2(_mm_sub_ps, x - y)
__MC_PS2(_mm_mul_ps, x * y)
__MC_PS2(_mm_div_ps, x / y)
/* SSE's min and max give the second operand when either is NaN */
__MC_PS2(_mm_min_ps, x < y ? x : y)
__MC_PS2(_mm_max_ps, x > y ? x : y)
__MC_SS2(_mm_add_ss, x + y)
__MC_SS2(_mm_sub_ss, x - y)
__MC_SS2(_mm_mul_ss, x * y)
__MC_SS2(_mm_div_ss, x / y)
__MC_SS2(_mm_min_ss, x < y ? x : y)
__MC_SS2(_mm_max_ss, x > y ? x : y)
__MC_PS2(_mm_and_ps, __mc_bitsf(__mc_fbits(x) & __mc_fbits(y)))
__MC_PS2(_mm_andnot_ps, __mc_bitsf(~__mc_fbits(x) & __mc_fbits(y)))
__MC_PS2(_mm_or_ps, __mc_bitsf(__mc_fbits(x) | __mc_fbits(y)))
__MC_PS2(_mm_xor_ps, __mc_bitsf(__mc_fbits(x) ^ __mc_fbits(y)))
__MC_PS2(_mm_cmpeq_ps, __mc_bitsf(x == y ? 0xffffffffu : 0u))
__MC_PS2(_mm_cmplt_ps, __mc_bitsf(x < y ? 0xffffffffu : 0u))
__MC_PS2(_mm_cmple_ps, __mc_bitsf(x <= y ? 0xffffffffu : 0u))
__MC_PS2(_mm_cmpgt_ps, __mc_bitsf(x > y ? 0xffffffffu : 0u))
__MC_PS2(_mm_cmpge_ps, __mc_bitsf(x >= y ? 0xffffffffu : 0u))
__MC_PS2(_mm_cmpneq_ps, __mc_bitsf(x != y ? 0xffffffffu : 0u))
static inline __m128 _mm_unpacklo_ps(__m128 a, __m128 b) { __m128 r = {a[0], b[0], a[1], b[1]}; return r; }
static inline __m128 _mm_unpackhi_ps(__m128 a, __m128 b) { __m128 r = {a[2], b[2], a[3], b[3]}; return r; }

static inline __m128 _mm_sqrt_ps(__m128 a) { for (int i = 0; i < 4; i++) a[i] = sqrtf(a[i]); return a; }
static inline __m128 _mm_sqrt_ss(__m128 a) { a[0] = sqrtf(a[0]); return a; }
static inline __m128 _mm_rcp_ps(__m128 a) { for (int i = 0; i < 4; i++) a[i] = 1.0f / a[i]; return a; }
static inline __m128 _mm_rsqrt_ps(__m128 a) { for (int i = 0; i < 4; i++) a[i] = 1.0f / sqrtf(a[i]); return a; }
static inline int _mm_movemask_ps(__m128 a) {
    int m = 0;
    for (int i = 0; i < 4; i++) m |= (int)(__mc_fbits(a[i]) >> 31) << i;
    return m;
}
static inline __m128 _mm_shuffle_ps(__m128 a, __m128 b, int imm) {
    __m128 r = {a[imm & 3], a[(imm >> 2) & 3], b[(imm >> 4) & 3], b[(imm >> 6) & 3]};
    return r;
}

/* conversions: rint rounds to nearest even; a value out of range gives the
 * "integer indefinite" value, as the instruction does */
static inline int _mm_cvtss_si32(__m128 a) {
    double r = rint((double)a[0]);
    return r >= -2147483648.0 && r < 2147483648.0 ? (int)r : (int)0x80000000u;
}
#define _mm_cvt_ss2si _mm_cvtss_si32
static inline long long _mm_cvtss_si64(__m128 a) {
    double r = rint((double)a[0]);
    return r >= -9223372036854775808.0 && r < 9223372036854775808.0 ? (long long)r : (long long)0x8000000000000000ull;
}
static inline int _mm_cvttss_si32(__m128 a) {
    double r = (double)a[0];
    return r > -2147483649.0 && r < 2147483648.0 ? (int)r : (int)0x80000000u;
}
#define _mm_cvtt_ss2si _mm_cvttss_si32
static inline long long _mm_cvttss_si64(__m128 a) {
    double r = (double)a[0];
    return r >= -9223372036854775808.0 && r < 9223372036854775808.0 ? (long long)r : (long long)0x8000000000000000ull;
}
static inline __m128 _mm_cvtsi32_ss(__m128 a, int b) { a[0] = (float)b; return a; }
static inline __m128 _mm_cvtsi64_ss(__m128 a, long long b) { a[0] = (float)b; return a; }

static inline void _mm_prefetch(const void *p, int hint) { (void)p; (void)hint; }
static inline void _mm_sfence(void) { __builtin_ia32_sfence(); }
static inline void _mm_pause(void) { __builtin_ia32_pause(); }

/* aligned memory: the block from malloc is kept just before the result */
static inline void *_mm_malloc(size_t size, size_t align) {
    if (align < sizeof(void *)) align = sizeof(void *);
    char *raw = (char *)malloc(size + align + sizeof(void *));
    if (!raw) return NULL;
    uintptr_t a = ((uintptr_t)(raw + sizeof(void *)) + align - 1) & ~(uintptr_t)(align - 1);
    ((void **)a)[-1] = raw;
    return (void *)a;
}
static inline void _mm_free(void *p) { if (p) free(((void **)p)[-1]); }

/* As in GCC: xmmintrin.h gives the SSE2 types and functions too. */
#include <emmintrin.h>

#endif
