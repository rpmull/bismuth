#ifndef _MC_MATH_H
#define _MC_MATH_H
#define INFINITY (__builtin_inff())
#define NAN (__builtin_nanf(""))
#define HUGE_VAL (__builtin_huge_val())
#define HUGE_VALF (__builtin_huge_valf())
#define M_PI 3.14159265358979323846
#define M_PI_2 1.57079632679489661923
#define M_PI_4 0.78539816339744830962
#define M_1_PI 0.31830988618379067154
#define M_2_PI 0.63661977236758134308
#define M_2_SQRTPI 1.12837916709551257390
#define M_E 2.7182818284590452354
#define M_LN2 0.69314718055994530942
#define M_LN10 2.30258509299404568402
#define M_LOG2E 1.4426950408889634074
#define M_LOG10E 0.43429448190325182765
#define M_SQRT2 1.41421356237309504880
#define M_SQRT1_2 0.70710678118654752440
#define FP_NAN 0
#define FP_INFINITE 1
#define FP_ZERO 2
#define FP_SUBNORMAL 3
#define FP_NORMAL 4
int __mc_isnan(double x);
int __mc_isinf(double x);
int __mc_isfinite(double x);
int __mc_signbit(double x);
int __mc_fpclassify(double x);
#define isnan(x) __mc_isnan(x)
#define isinf(x) __mc_isinf(x)
#define isfinite(x) __mc_isfinite(x)
#define signbit(x) __mc_signbit(x)
#define fpclassify(x) __mc_fpclassify(x)
#define isnormal(x) (__mc_fpclassify(x) == FP_NORMAL)
double acos(double x);
double asin(double x);
double atan(double x);
double atan2(double y, double x);
double cos(double x);
double sin(double x);
double tan(double x);
double acosh(double x);
double asinh(double x);
double atanh(double x);
double cosh(double x);
double sinh(double x);
double tanh(double x);
double exp(double x);
double exp2(double x);
double expm1(double x);
double log(double x);
double log10(double x);
double log1p(double x);
double log2(double x);
double pow(double x, double y);
double sqrt(double x);
double cbrt(double x);
double hypot(double x, double y);
double ceil(double x);
double floor(double x);
double round(double x);
double trunc(double x);
double rint(double x);
double nearbyint(double x);
long lrint(double x);
long lround(double x);
long long llrint(double x);
double fabs(double x);
double fmod(double x, double y);
double fmax(double x, double y);
double fmin(double x, double y);
double frexp(double x, int *e);
double ldexp(double x, int e);
double modf(double x, double *ip);
double copysign(double x, double y);
double nextafter(double x, double y);
double scalbn(double x, int n);
double fma(double x, double y, double z);
float fmaf(float x, float y, float z);
float fabsf(float x);
float sqrtf(float x);
float floorf(float x);
float ceilf(float x);
float roundf(float x);
float truncf(float x);
float fminf(float x, float y);
float fmaxf(float x, float y);
float powf(float x, float y);
static inline float rintf(float x) { return (float)rint(x); }
static inline long lrintf(float x) { return lrint(x); }
static inline long long llrintf(float x) { return llrint(x); }
static inline long lroundf(float x) { return lround(x); }
static inline long long llround(double x) { return lround(x); }
static inline long long llroundf(float x) { return lround(x); }
static inline float nearbyintf(float x) { return (float)nearbyint(x); }
static inline float fmodf(float x, float y) { return (float)fmod(x, y); }
static inline float expf(float x) { return (float)exp(x); }
static inline float exp2f(float x) { return (float)exp2(x); }
static inline float logf(float x) { return (float)log(x); }
static inline float log2f(float x) { return (float)log2(x); }
static inline float log10f(float x) { return (float)log10(x); }
static inline float sinf(float x) { return (float)sin(x); }
static inline float cosf(float x) { return (float)cos(x); }
static inline float tanf(float x) { return (float)tan(x); }
static inline float sinhf(float x) { return (float)sinh(x); }
static inline float coshf(float x) { return (float)cosh(x); }
static inline float tanhf(float x) { return (float)tanh(x); }
static inline float asinhf(float x) { return (float)asinh(x); }
static inline float acoshf(float x) { return (float)acosh(x); }
static inline float atanhf(float x) { return (float)atanh(x); }
static inline float expm1f(float x) { return (float)expm1(x); }
static inline float log1pf(float x) { return (float)log1p(x); }
static inline double fdim(double x, double y) { return x <= y ? 0.0 : x - y; }
static inline float fdimf(float x, float y) { return x <= y ? 0.0f : x - y; }
static inline float asinf(float x) { return (float)asin(x); }
static inline float acosf(float x) { return (float)acos(x); }
static inline float atanf(float x) { return (float)atan(x); }
static inline float atan2f(float y, float x) { return (float)atan2(y, x); }
static inline float hypotf(float x, float y) { return (float)hypot(x, y); }
static inline float cbrtf(float x) { return (float)cbrt(x); }
static inline float copysignf(float x, float y) { return (float)copysign(x, y); }
static inline float ldexpf(float x, int e) { return (float)ldexp(x, e); }
static inline float frexpf(float x, int *e) { return (float)frexp(x, e); }
static inline float scalbnf(float x, int n) { return (float)scalbn(x, n); }
#endif
