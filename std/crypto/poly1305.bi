// Poly1305 (RFC 8439), the one-time authenticator of ChaCha20-Poly1305,
// in base 2^64: the accumulator is two 64-bit limbs and a few bits above
// them, each block takes four 64x64->128-bit products (core.mulWide) and
// two small ones, and the reduction mod 2^130 - 5 stays partial until the
// end, as in OpenSSL's 64-bit code. No branches or table lookups depend on
// the key or the message.
//
//   let tag = crypto.poly1305(oneTimeKey, message)?;   // 32-byte key, 16-byte tag

// Poly1305 computes a tag incrementally: update as often as needed, then
// finish. A key must authenticate only one message.
struct Poly1305 {
    priv u64 r0; priv u64 r1;               // r, clamped
    priv u64 h0; priv u64 h1; priv u64 h2;  // the accumulator; h2 holds a few bits
    priv u64 s0; priv u64 s1;               // s, the key's second half
    priv [16]u8 buf;    // a partial block
    priv int n;         // bytes in buf

    fn new(view List<u8> key) : Poly1305 ! CryptoError unsafe {
        if key.len != 32 { return CryptoError.Invalid("poly1305: key is {key.len} bytes, not 32"); }
        Poly1305.newRaw(dataOf(key))
    }

    // newRaw keys a Poly1305 with the 32 bytes at k.
    unsafe fn newRaw(*u8 k) : Poly1305 {
        var [16]u8 buf;
        Poly1305 {
            r0: le64(k, 0) & 0x0ffffffc0fffffff,
            r1: le64(k, 8) & 0x0ffffffc0ffffffc,
            h0: 0, h1: 0, h2: 0,
            s0: le64(k, 16), s1: le64(k, 24),
            buf: buf, n: 0,
        }
    }

    fn update(ref self, view List<u8> data) unsafe { ref self.updateRaw(dataOf(data), data.len); }

    // updateRaw authenticates the n bytes at p.
    unsafe fn updateRaw(ref self, *u8 p, int n) {
        if n <= 0 { return; }
        let buf = mem.cast<u8>(mem.addr(self.buf));
        var at = p;
        var left = n;
        if self.n > 0 {
            let take = min(16 - self.n, left);
            core.memcpy(mem.offset(buf, self.n), at, take);
            self.n += take;
            if self.n < 16 { return; }
            ref self.blocks(buf, 1, 1);
            self.n = 0;
            at = mem.offset(at, take);
            left -= take;
        }
        let whole = left >> 4;
        if whole > 0 {
            ref self.blocks(at, whole, 1);
            at = mem.offset(at, whole * 16);
            left -= whole * 16;
        }
        if left > 0 {
            core.memcpy(buf, at, left);
            self.n = left;
        }
    }

    // padTo16 feeds zero bytes up to the next 16-byte boundary, as the
    // AEAD construction pads its parts.
    fn padTo16(ref self) unsafe {
        if self.n == 0 { return; }
        let buf = mem.cast<u8>(mem.addr(self.buf));
        core.memset(mem.offset(buf, self.n), 0, 16 - self.n);
        ref self.blocks(buf, 1, 1);
        self.n = 0;
    }

    // blocks absorbs count 16-byte blocks at p, each with hibit added at
    // bit 128 (1; 0 for a final block that carries its own padding byte).
    @noinline
    priv unsafe fn blocks(ref self, *u8 p, int count, u64 hibit) {
        let r0 = self.r0;
        let r1 = self.r1;
        let s1 = r1 + (r1 >> 2);
        var h0 = self.h0;
        var h1 = self.h1;
        var h2 = self.h2;
        var at = 0;
        var left = count;
        while left > 0 {
            polyBlock(ref h0, ref h1, ref h2, r0, r1, s1, mem.offset(p, at), hibit);
            at += 16;
            left -= 1;
        }
        self.h0 = h0;
        self.h1 = h1;
        self.h2 = h2;
    }

    // finish returns the 16-byte tag.
    fn finish(self) : List<u8> unsafe {
        let out = mem.alloc<u8>(16);
        ref self.finishInto(out);
        List<u8>.fromRaw(out, 16, 16)
    }

    // finishInto writes the 16-byte tag to out and spends the Poly1305.
    unsafe fn finishInto(ref self, *u8 out) {
        if self.n > 0 {
            let buf = mem.cast<u8>(mem.addr(self.buf));
            buf[self.n] = 1;
            if self.n + 1 < 16 { core.memset(mem.offset(buf, self.n + 1), 0, 15 - self.n); }
            ref self.blocks(buf, 1, 0);
            self.n = 0;
        }
        // h < 2p here: h + 5 - 2^130 is h mod p when it does not go
        // negative, that is when h + 5 reaches 2^130
        let (g0, c0) = core.addCarry(self.h0, 5, 0);
        let (g1, c1) = core.addCarry(self.h1, 0, c0);
        let keepG = ctMask64((self.h2 + c1) >> 2);
        let m0 = (self.h0 & ~keepG) | (g0 & keepG);
        let m1 = (self.h1 & ~keepG) | (g1 & keepG);
        // h mod 2^128, plus s
        let (t0, c2) = core.addCarry(m0, self.s0, 0);
        putLe64(out, 0, t0);
        putLe64(out, 8, m1 + self.s1 + c2);
        self.h0 = 0;
        self.h1 = 0;
        self.h2 = 0;
        self.s0 = 0;
        self.s1 = 0;
    }
}

// polyBlock absorbs the 16-byte block at p, with hibit added at bit 128,
// into the accumulator (h0, h1, h2) under r = (r0, r1); s1 is r1 + r1/4:
// 2^130 = 5 (mod p) and r1's low two bits are clear, so the part of
// h1 * r1 at 2^128 folds back down as h1 * s1. (chachaPoly4 calls it
// between ChaCha20's rounds too.)
@inline
fn polyBlock(ref u64 h0, ref u64 h1, ref u64 h2, u64 r0, u64 r1, u64 s1, *u8 p, u64 hibit) unsafe {
    // h += m
    let (a0, c0) = core.addCarry(h0, le64(p, 0), 0);
    let (a1, c1) = core.addCarry(h1, le64(p, 8), c0);
    let g2 = h2 + c1 + hibit;
    // h *= r, partially reduced: d0 + d1 * 2^64 + g2 * r0 * 2^128
    let (p0h, p0l) = core.mulWide(a0, r0);
    let (p1h, p1l) = core.mulWide(a1, s1);
    let (p2h, p2l) = core.mulWide(a0, r1);
    let (p3h, p3l) = core.mulWide(a1, r0);
    let (d0l, e0) = core.addCarry(p0l, p1l, 0);
    let d0h = p0h + p1h + e0;
    let (d1a, e1) = core.addCarry(p2l, p3l, 0);
    let (d1b, e2) = core.addCarry(d1a, g2 * s1, 0);
    let (d1l, e3) = core.addCarry(d1b, d0h, 0);
    let top = g2 * r0 + p2h + p3h + e1 + e2 + e3;
    // the bits from 2^130 up come back in times 5
    let q = top >> 2;
    let (b0, f0) = core.addCarry(d0l, q + (q << 2), 0);
    let (b1, f1) = core.addCarry(d1l, 0, f0);
    h0 = b0;
    h1 = b1;
    h2 = (top & 3) + f1;
}

// poly1305 returns the 16-byte tag of data under a 32-byte one-time key.
fn poly1305(view List<u8> key, view List<u8> data) : List<u8> ! CryptoError {
    var m = Poly1305.new(key)?;
    ref m.update(data);
    m.finish()
}
