// ChaCha20-Poly1305 (RFC 8439) on 1400-byte packets, as a WireGuard
// device seals and opens them: 200000 packets, each sealed in place with
// a counter nonce and no associated data, then opened in place. Prints a
// checksum of the tags; with an argument, also the rate. Portable C: one
// ChaCha20 block at a time and Poly1305 in 64-bit limbs (unsigned
// __int128), as the reference implementations write them.
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#define ROTL(x, n) (((x) << (n)) | ((x) >> (32 - (n))))
#define QR(a, b, c, d) \
    a += b; d ^= a; d = ROTL(d, 16); c += d; b ^= c; b = ROTL(b, 12); \
    a += b; d ^= a; d = ROTL(d, 8); c += d; b ^= c; b = ROTL(b, 7);

static uint32_t le32(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }
static uint64_t le64(const uint8_t *p) { uint64_t v; memcpy(&v, p, 8); return v; }

static void chacha_block(const uint32_t in[16], uint8_t out[64]) {
    uint32_t x[16];
    memcpy(x, in, 64);
    for (int i = 0; i < 10; i++) {
        QR(x[0], x[4], x[8], x[12]) QR(x[1], x[5], x[9], x[13]) QR(x[2], x[6], x[10], x[14]) QR(x[3], x[7], x[11], x[15])
        QR(x[0], x[5], x[10], x[15]) QR(x[1], x[6], x[11], x[12]) QR(x[2], x[7], x[8], x[13]) QR(x[3], x[4], x[9], x[14])
    }
    for (int i = 0; i < 16; i++) { uint32_t v = x[i] + in[i]; memcpy(out + 4 * i, &v, 4); }
}

// chacha_xor xors n bytes of keystream from block counter ctr into p.
static void chacha_xor(uint32_t st[16], uint32_t ctr, uint8_t *p, size_t n) {
    uint8_t ks[64];
    for (size_t at = 0; at < n; at += 64) {
        st[12] = ctr++;
        chacha_block(st, ks);
        size_t m = n - at < 64 ? n - at : 64;
        for (size_t i = 0; i < m; i++) p[at + i] ^= ks[i];
    }
}

typedef struct { uint64_t r0, r1, h0, h1, h2, s0, s1; } poly;

static void poly_init(poly *m, const uint8_t k[32]) {
    m->r0 = le64(k) & 0x0ffffffc0fffffffull;
    m->r1 = le64(k + 8) & 0x0ffffffc0ffffffcull;
    m->h0 = m->h1 = m->h2 = 0;
    m->s0 = le64(k + 16);
    m->s1 = le64(k + 24);
}

// poly_blocks absorbs n bytes (a multiple of 16) at p.
static void poly_blocks(poly *m, const uint8_t *p, size_t n, uint64_t hibit) {
    uint64_t r0 = m->r0, r1 = m->r1, s1 = r1 + (r1 >> 2), h0 = m->h0, h1 = m->h1, h2 = m->h2;
    for (; n >= 16; n -= 16, p += 16) {
        unsigned __int128 d0 = (unsigned __int128)h0 + le64(p);
        h0 = (uint64_t)d0;
        unsigned __int128 d1 = (unsigned __int128)h1 + (d0 >> 64) + le64(p + 8);
        h1 = (uint64_t)d1;
        h2 += (uint64_t)(d1 >> 64) + hibit;
        d0 = (unsigned __int128)h0 * r0 + (unsigned __int128)h1 * s1;
        d1 = (unsigned __int128)h0 * r1 + (unsigned __int128)h1 * r0 + h2 * s1;
        h2 = h2 * r0;
        h0 = (uint64_t)d0;
        d1 += d0 >> 64;
        h1 = (uint64_t)d1;
        h2 += (uint64_t)(d1 >> 64);
        uint64_t c = (h2 >> 2) + (h2 & ~3ull);
        h2 &= 3;
        h0 += c;
        c = h0 < c;
        h1 += c;
        h2 += h1 < c;
    }
    m->h0 = h0; m->h1 = h1; m->h2 = h2;
}

static void poly_padded(poly *m, const uint8_t *p, size_t n) {
    poly_blocks(m, p, n & ~(size_t)15, 1);
    if (n & 15) {
        uint8_t b[16] = {0};
        memcpy(b, p + (n & ~(size_t)15), n & 15);
        poly_blocks(m, b, 16, 1);
    }
}

static void poly_finish(poly *m, uint8_t tag[16]) {
    unsigned __int128 t = (unsigned __int128)m->h0 + 5;
    uint64_t g0 = (uint64_t)t;
    t = (unsigned __int128)m->h1 + (t >> 64);
    uint64_t g1 = (uint64_t)t;
    uint64_t mask = 0 - ((m->h2 + (uint64_t)(t >> 64)) >> 2);
    uint64_t h0 = (m->h0 & ~mask) | (g0 & mask), h1 = (m->h1 & ~mask) | (g1 & mask);
    t = (unsigned __int128)h0 + m->s0;
    h0 = (uint64_t)t;
    h1 = h1 + m->s1 + (uint64_t)(t >> 64);
    memcpy(tag, &h0, 8);
    memcpy(tag + 8, &h1, 8);
}

static void aead_tag(uint32_t st[16], const uint8_t *ct, size_t n, uint8_t tag[16]) {
    uint8_t otk[64] = {0};
    chacha_xor(st, 0, otk, 64);
    poly m;
    poly_init(&m, otk);
    poly_padded(&m, ct, n);
    uint8_t lens[16];
    uint64_t a = 0, b = n;
    memcpy(lens, &a, 8);
    memcpy(lens + 8, &b, 8);
    poly_blocks(&m, lens, 16, 1);
    poly_finish(&m, tag);
}

static void aead_init(uint32_t st[16], const uint8_t key[32], const uint8_t nonce[12]) {
    st[0] = 0x61707865; st[1] = 0x3320646e; st[2] = 0x79622d32; st[3] = 0x6b206574;
    for (int i = 0; i < 8; i++) st[4 + i] = le32(key + 4 * i);
    st[13] = le32(nonce); st[14] = le32(nonce + 4); st[15] = le32(nonce + 8);
}

// seal encrypts the n bytes at p in place and writes the tag after them.
static void seal(const uint8_t key[32], const uint8_t nonce[12], uint8_t *p, size_t n) {
    uint32_t st[16];
    aead_init(st, key, nonce);
    chacha_xor(st, 1, p, n);
    aead_tag(st, p, n, p + n);
}

// open checks the tag after the n bytes at p and decrypts them in place.
static int open_(const uint8_t key[32], const uint8_t nonce[12], uint8_t *p, size_t n) {
    uint32_t st[16];
    uint8_t tag[16];
    aead_init(st, key, nonce);
    aead_tag(st, p, n, tag);
    uint8_t diff = 0;
    for (int i = 0; i < 16; i++) diff |= tag[i] ^ p[n + i];
    if (diff) return 0;
    chacha_xor(st, 1, p, n);
    return 1;
}

int main(int argc, char **argv) {
    enum { PACKETS = 200000, SIZE = 1400 };
    static uint8_t key[32], buf[SIZE + 16], nonce[12];
    for (int i = 0; i < 32; i++) key[i] = (uint8_t)(i * 7 + 1);
    for (int i = 0; i < SIZE; i++) buf[i] = (uint8_t)(i * 31 + 7);
    uint64_t sum = 0;
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    for (long i = 0; i < PACKETS; i++) {
        uint64_t ctr = (uint64_t)i;
        memcpy(nonce + 4, &ctr, 8);
        seal(key, nonce, buf, SIZE);
        sum = ((sum << 1) | (sum >> 63)) ^ le64(buf + SIZE);
        if (!open_(key, nonce, buf, SIZE)) { printf("open failed\n"); return 1; }
    }
    clock_gettime(CLOCK_MONOTONIC, &t1);
    double dt = (double)(t1.tv_sec - t0.tv_sec) + (double)(t1.tv_nsec - t0.tv_nsec) / 1e9;
    printf("%llx %d %d %d\n", (unsigned long long)sum, SIZE, buf[0], buf[SIZE - 1]);
    if (argc > 1) printf("seal+open %g MB/s, %g packets/s\n", (double)PACKETS * SIZE * 2 / dt / 1e6, PACKETS / dt);
    return 0;
}
