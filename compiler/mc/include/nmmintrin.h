#ifndef _MC_NMMINTRIN_H
#define _MC_NMMINTRIN_H
/* SSE4.2 in portable C (see xmmintrin.h): popcnt and CRC-32C. */
#include <smmintrin.h>
#include <popcntintrin.h>
__MC_EPI2(_mm_cmpgt_epi64, int64_t, 2, x > y ? -1 : 0)
/* CRC-32C (Castagnoli), one bit at a time */
static inline unsigned int __mc_crc32c(unsigned int c, unsigned long long v, int bytes) {
    for (int i = 0; i < bytes; i++) {
        c ^= (unsigned int)(v >> (8 * i)) & 0xff;
        for (int k = 0; k < 8; k++) c = (c >> 1) ^ (0x82f63b78u & (0u - (c & 1)));
    }
    return c;
}
static inline unsigned int _mm_crc32_u8(unsigned int c, unsigned char v) { return __mc_crc32c(c, v, 1); }
static inline unsigned int _mm_crc32_u16(unsigned int c, unsigned short v) { return __mc_crc32c(c, v, 2); }
static inline unsigned int _mm_crc32_u32(unsigned int c, unsigned int v) { return __mc_crc32c(c, v, 4); }
static inline unsigned long long _mm_crc32_u64(unsigned long long c, unsigned long long v) { return __mc_crc32c((unsigned int)c, v, 8); }
#endif
