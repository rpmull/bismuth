// Poly1305 (RFC 8439), the one-time authenticator of ChaCha20-Poly1305,
// in 26-bit limbs with 64-bit products (poly1305-donna's 32-bit form). No
// branches or table lookups depend on the key or the message.
//
//   let tag = crypto.poly1305(oneTimeKey, message)?;   // 32-byte key, 16-byte tag

const P1305_MASK = 0x3ffffff;

// Poly1305 computes a tag incrementally: update as often as needed, then
// finish. A key must authenticate only one message.
struct Poly1305 {
    priv u64 r0; priv u64 r1; priv u64 r2; priv u64 r3; priv u64 r4;
    priv u64 h0; priv u64 h1; priv u64 h2; priv u64 h3; priv u64 h4;
    priv [4]u32 pad;    // s, the key's second half
    priv [16]u8 buf;    // a partial block
    priv int n;         // bytes in buf

    fn new(view List<u8> key) : Poly1305 ! CryptoError unsafe {
        if key.len != 32 { return CryptoError.Invalid("poly1305: key is {key.len} bytes, not 32"); }
        Poly1305.newRaw(dataOf(key))
    }

    // newRaw keys a Poly1305 with the 32 bytes at k.
    unsafe fn newRaw(*u8 k) : Poly1305 {
        var [4]u32 pad;
        for i in 0..4 { pad[i] = le32(k, 16 + i * 4); }
        var [16]u8 buf;
        Poly1305 {
            r0: u64(le32(k, 0) & 0x3ffffff),
            r1: u64((le32(k, 3) >> 2) & 0x3ffff03),
            r2: u64((le32(k, 6) >> 4) & 0x3ffc0ff),
            r3: u64((le32(k, 9) >> 6) & 0x3f03fff),
            r4: u64((le32(k, 12) >> 8) & 0x00fffff),
            h0: 0, h1: 0, h2: 0, h3: 0, h4: 0,
            pad: pad, buf: buf, n: 0,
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
            ref self.blocks(buf, 1, 1 << 24);
            self.n = 0;
            at = mem.offset(at, take);
            left -= take;
        }
        let whole = left >> 4;
        if whole > 0 {
            ref self.blocks(at, whole, 1 << 24);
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
        ref self.blocks(buf, 1, 1 << 24);
        self.n = 0;
    }

    // blocks absorbs count 16-byte blocks at p, each with hibit added at
    // bit 128 (1 << 24 in the top limb; 0 for a final padded block).
    @noinline
    priv unsafe fn blocks(ref self, *u8 p, int count, u64 hibit) {
        let r0 = self.r0;
        let r1 = self.r1;
        let r2 = self.r2;
        let r3 = self.r3;
        let r4 = self.r4;
        let s1 = r1 * 5;
        let s2 = r2 * 5;
        let s3 = r3 * 5;
        let s4 = r4 * 5;
        var h0 = self.h0;
        var h1 = self.h1;
        var h2 = self.h2;
        var h3 = self.h3;
        var h4 = self.h4;
        var at = 0;
        var left = count;
        while left > 0 {
            h0 += u64(le32(p, at) & 0x3ffffff);
            h1 += u64((le32(p, at + 3) >> 2) & 0x3ffffff);
            h2 += u64((le32(p, at + 6) >> 4) & 0x3ffffff);
            h3 += u64((le32(p, at + 9) >> 6) & 0x3ffffff);
            h4 += u64(le32(p, at + 12) >> 8) | hibit;
            let d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1;
            var d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2;
            var d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3;
            var d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4;
            var d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0;
            var c = d0 >> 26;
            h0 = d0 & P1305_MASK;
            d1 += c;
            c = d1 >> 26;
            h1 = d1 & P1305_MASK;
            d2 += c;
            c = d2 >> 26;
            h2 = d2 & P1305_MASK;
            d3 += c;
            c = d3 >> 26;
            h3 = d3 & P1305_MASK;
            d4 += c;
            c = d4 >> 26;
            h4 = d4 & P1305_MASK;
            h0 += c * 5;
            c = h0 >> 26;
            h0 = h0 & P1305_MASK;
            h1 += c;
            at += 16;
            left -= 1;
        }
        self.h0 = h0;
        self.h1 = h1;
        self.h2 = h2;
        self.h3 = h3;
        self.h4 = h4;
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
        var h0 = self.h0;
        var h1 = self.h1;
        var h2 = self.h2;
        var h3 = self.h3;
        var h4 = self.h4;
        var c = h1 >> 26;
        h1 = h1 & P1305_MASK;
        h2 += c;
        c = h2 >> 26;
        h2 = h2 & P1305_MASK;
        h3 += c;
        c = h3 >> 26;
        h3 = h3 & P1305_MASK;
        h4 += c;
        c = h4 >> 26;
        h4 = h4 & P1305_MASK;
        h0 += c * 5;
        c = h0 >> 26;
        h0 = h0 & P1305_MASK;
        h1 += c;
        // g = h + 5 - 2^130; take g when it does not go negative, that is
        // when h >= p
        var g0 = h0 + 5;
        c = g0 >> 26;
        g0 = g0 & P1305_MASK;
        var g1 = h1 + c;
        c = g1 >> 26;
        g1 = g1 & P1305_MASK;
        var g2 = h2 + c;
        c = g2 >> 26;
        g2 = g2 & P1305_MASK;
        var g3 = h3 + c;
        c = g3 >> 26;
        g3 = g3 & P1305_MASK;
        let g4 = h4 + c - (1 << 26);
        let keepG = ctMask64(1 ^ (g4 >> 63));
        h0 = (h0 & ~keepG) | (g0 & keepG);
        h1 = (h1 & ~keepG) | (g1 & keepG);
        h2 = (h2 & ~keepG) | (g2 & keepG);
        h3 = (h3 & ~keepG) | (g3 & keepG);
        h4 = (h4 & ~keepG) | (g4 & keepG & P1305_MASK);
        // h mod 2^128, plus s
        let w0 = (h0 | (h1 << 26)) & 0xffffffff;
        let w1 = ((h1 >> 6) | (h2 << 20)) & 0xffffffff;
        let w2 = ((h2 >> 12) | (h3 << 14)) & 0xffffffff;
        let w3 = ((h3 >> 18) | (h4 << 8)) & 0xffffffff;
        var f = w0 + u64(self.pad[0]);
        putLe32(out, 0, u32.wrap(f));
        f = w1 + u64(self.pad[1]) + (f >> 32);
        putLe32(out, 4, u32.wrap(f));
        f = w2 + u64(self.pad[2]) + (f >> 32);
        putLe32(out, 8, u32.wrap(f));
        f = w3 + u64(self.pad[3]) + (f >> 32);
        putLe32(out, 12, u32.wrap(f));
        self.h0 = 0;
        self.h1 = 0;
        self.h2 = 0;
        self.h3 = 0;
        self.h4 = 0;
    }
}

// poly1305 returns the 16-byte tag of data under a 32-byte one-time key.
fn poly1305(view List<u8> key, view List<u8> data) : List<u8> ! CryptoError {
    var m = Poly1305.new(key)?;
    ref m.update(data);
    m.finish()
}
