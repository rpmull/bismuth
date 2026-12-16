#ifndef _MC_POPCNTINTRIN_H
#define _MC_POPCNTINTRIN_H
static inline int _mm_popcnt_u32(unsigned int a) { return __builtin_popcount(a); }
static inline long long _mm_popcnt_u64(unsigned long long a) { return __builtin_popcountll(a); }
#endif
