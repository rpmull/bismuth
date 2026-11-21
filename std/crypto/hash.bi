// crypto: hashes (SHA-1, SHA-224, SHA-256, SHA-384, SHA-512, SHA-512/256),
// HMAC, HKDF, PBKDF2, a constant-time compare and secure random bytes from
// the OS. The rest of the namespace: BLAKE2b (blake2b.bi), ChaCha20,
// Poly1305 and their AEADs (chacha.bi, poly1305.bi, aead.bi), AES and
// AES-GCM (aes.bi, gcm.bi), X25519 and Ed25519 (x25519.bi, ed25519.bi),
// P-256 (p256.bi), RSA verification (rsa.bi) and key encodings (keys.bi).
//
//   let digest = crypto.sha256("abc".bytes());          // List<u8>, 32 bytes
//   print("{digest:hex}");
//   var h = crypto.Hasher.new(crypto.Hash.Sha512);       // incremental
//   ref h.update(part1);
//   ref h.update(part2);
//   let d = h.finish();
//   let tag = crypto.hmac(crypto.Hash.Sha256, key, message);
//   let key = crypto.randomBytes(32)?;
//
// SHA-1 is here for protocols that need it (the WebSocket handshake,
// HMAC-SHA1 in TOTP); it is broken for collision resistance.

// CryptoError is what the fallible calls return.
enum CryptoError {
    Invalid(str why),   // an argument out of range, such as an HKDF length or a key size
    Random(str why),    // the OS gave no random bytes
    Auth,               // a sealed message failed authentication: tampered, or the wrong key or nonce
    Encoding(str why),  // a key, point or DER/PEM structure that does not decode
}

// Hash names a hash function.
enum Hash { Sha1, Sha224, Sha256, Sha384, Sha512, Sha512t256 }

impl Hash {
    // size is the length of a digest in bytes.
    fn size(self) : int {
        match self {
            Sha1 => 20,
            Sha224 => 28,
            Sha256 => 32,
            Sha384 => 48,
            Sha512 => 64,
            Sha512t256 => 32,
        }
    }

    // blockSize is the length of the blocks the hash consumes, which HMAC
    // pads its key to.
    fn blockSize(self) : int {
        match self {
            Sha384 => 128,
            Sha512 => 128,
            Sha512t256 => 128,
            _ => 64,
        }
    }

    fn name(self) : str {
        match self {
            Sha1 => "SHA-1",
            Sha224 => "SHA-224",
            Sha256 => "SHA-256",
            Sha384 => "SHA-384",
            Sha512 => "SHA-512",
            Sha512t256 => "SHA-512/256",
        }
    }
}

// Hasher hashes data given in pieces: update as often as needed, then
// finish. finish works on a copy, so a hasher can go on after it.
struct Hasher {
    priv Hash algo;
    priv [8]u64 st;     // chaining state: 5 or 8 u32 words, or 8 u64 words
    priv [128]u8 buf;   // a partial block
    priv int n;         // bytes in buf
    priv u64 total;     // bytes hashed

    fn new(Hash algo) : Hasher {
        var [8]u64 st;
        var [128]u8 buf;
        var h = Hasher { algo: algo, st: st, buf: buf, n: 0, total: 0 };
        ref h.reset();
        h
    }

    fn algo(view self) : Hash { self.algo }

    // reset starts over, as a new hasher of the same function.
    fn reset(ref self) unsafe {
        self.n = 0;
        self.total = 0;
        let w = mem.cast<u32>(mem.addr(self.st));
        match self.algo {
            Sha1 => {
                w[0] = 0x67452301;
                w[1] = 0xefcdab89;
                w[2] = 0x98badcfe;
                w[3] = 0x10325476;
                w[4] = 0xc3d2e1f0;
            },
            Sha224 => {
                w[0] = 0xc1059ed8;
                w[1] = 0x367cd507;
                w[2] = 0x3070dd17;
                w[3] = 0xf70e5939;
                w[4] = 0xffc00b31;
                w[5] = 0x68581511;
                w[6] = 0x64f98fa7;
                w[7] = 0xbefa4fa4;
            },
            Sha256 => {
                w[0] = 0x6a09e667;
                w[1] = 0xbb67ae85;
                w[2] = 0x3c6ef372;
                w[3] = 0xa54ff53a;
                w[4] = 0x510e527f;
                w[5] = 0x9b05688c;
                w[6] = 0x1f83d9ab;
                w[7] = 0x5be0cd19;
            },
            Sha384 => {
                self.st[0] = 0xcbbb9d5dc1059ed8;
                self.st[1] = 0x629a292a367cd507;
                self.st[2] = 0x9159015a3070dd17;
                self.st[3] = 0x152fecd8f70e5939;
                self.st[4] = 0x67332667ffc00b31;
                self.st[5] = 0x8eb44a8768581511;
                self.st[6] = 0xdb0c2e0d64f98fa7;
                self.st[7] = 0x47b5481dbefa4fa4;
            },
            Sha512 => {
                self.st[0] = 0x6a09e667f3bcc908;
                self.st[1] = 0xbb67ae8584caa73b;
                self.st[2] = 0x3c6ef372fe94f82b;
                self.st[3] = 0xa54ff53a5f1d36f1;
                self.st[4] = 0x510e527fade682d1;
                self.st[5] = 0x9b05688c2b3e6c1f;
                self.st[6] = 0x1f83d9abfb41bd6b;
                self.st[7] = 0x5be0cd19137e2179;
            },
            Sha512t256 => {
                self.st[0] = 0x22312194fc2bf72c;
                self.st[1] = 0x9f555fa3c84c64c2;
                self.st[2] = 0x2393b86b6f53b151;
                self.st[3] = 0x963877195940eabd;
                self.st[4] = 0x96283ee2a88effe3;
                self.st[5] = 0xbe5e1e2553863992;
                self.st[6] = 0x2b0199fc2c85b8aa;
                self.st[7] = 0x0eb72ddc81c52ca2;
            },
        }
    }

    fn update(ref self, view List<u8> data) unsafe { ref self.updateRaw(data.asSlice().data(), data.len); }

    fn updateStr(ref self, view str s) unsafe { ref self.updateRaw(s.cstr(), s.len()); }

    fn updateSlice(ref self, view Slice<u8> data) unsafe { ref self.updateRaw(data.data(), data.len()); }

    // updateRaw hashes the n bytes at p.
    unsafe fn updateRaw(ref self, *u8 p, int n) {
        if n <= 0 { return; }
        self.total += u64(n);
        let bs = self.algo.blockSize();
        let buf = mem.cast<u8>(mem.addr(self.buf));
        var at = p;
        var left = n;
        if self.n > 0 {
            let take = min(bs - self.n, left);
            core.memcpy(mem.offset(buf, self.n), at, take);
            self.n += take;
            if self.n < bs { return; }
            ref self.blocks(buf, 1);
            self.n = 0;
            at = mem.offset(at, take);
            left -= take;
        }
        let whole = bs == 64 ? left >> 6 : left >> 7;
        if whole > 0 {
            ref self.blocks(at, whole);
            at = mem.offset(at, whole * bs);
            left -= whole * bs;
        }
        if left > 0 {
            core.memcpy(buf, at, left);
            self.n = left;
        }
    }

    priv unsafe fn blocks(ref self, *u8 p, int count) {
        match self.algo {
            Sha1 => sha1Blocks(mem.cast<u32>(mem.addr(self.st)), p, count),
            Sha224 => sha256Blocks(mem.cast<u32>(mem.addr(self.st)), p, count),
            Sha256 => sha256Blocks(mem.cast<u32>(mem.addr(self.st)), p, count),
            Sha384 => sha512Blocks(mem.cast<u64>(mem.addr(self.st)), p, count),
            Sha512 => sha512Blocks(mem.cast<u64>(mem.addr(self.st)), p, count),
            Sha512t256 => sha512Blocks(mem.cast<u64>(mem.addr(self.st)), p, count),
        }
    }

    // finish returns the digest of everything hashed so far.
    fn finish(self) : List<u8> unsafe {
        let size = self.algo.size();
        let out = mem.alloc<u8>(size);
        ref self.finishInto(out);
        List<u8>.fromRaw(out, size, size)
    }

    // finishInto pads the message and writes the digest (algo.size() bytes)
    // to out. The hasher is spent: reset it to use it again.
    unsafe fn finishInto(ref self, *u8 out) {
        let bs = self.algo.blockSize();
        let buf = mem.cast<u8>(mem.addr(self.buf));
        buf[self.n] = 0x80;
        var n = self.n + 1;
        let lenAt = bs == 64 ? 56 : 112;
        if n > lenAt {
            core.memset(mem.offset(buf, n), 0, bs - n);
            ref self.blocks(buf, 1);
            n = 0;
        }
        core.memset(mem.offset(buf, n), 0, lenAt - n);
        if bs == 128 { putBe64(buf, 112, self.total >> 61); }
        putBe64(buf, bs - 8, self.total << 3);
        ref self.blocks(buf, 1);
        self.n = 0;
        let size = self.algo.size();
        if bs == 128 {
            for i in 0..size / 8 { putBe64(out, i * 8, self.st[i]); }
        } else {
            let w = mem.cast<u32>(mem.addr(self.st));
            for i in 0..size / 4 { putBe32(out, i * 4, w[i]); }
        }
    }

    // restartFrom makes this hasher continue from h, which must be at a
    // block boundary; HMAC keeps its keyed states this way.
    priv fn restartFrom(ref self, view Hasher h) {
        self.algo = h.algo;
        self.st = h.st;
        self.total = h.total;
        self.n = 0;
    }
}

// hash returns the digest of data under algo.
fn hash(Hash algo, view List<u8> data) : List<u8> {
    var h = Hasher.new(algo);
    ref h.update(data);
    h.finish()
}

fn sha1(view List<u8> data) : List<u8> { hash(Hash.Sha1, data) }
fn sha224(view List<u8> data) : List<u8> { hash(Hash.Sha224, data) }
fn sha256(view List<u8> data) : List<u8> { hash(Hash.Sha256, data) }
fn sha384(view List<u8> data) : List<u8> { hash(Hash.Sha384, data) }
fn sha512(view List<u8> data) : List<u8> { hash(Hash.Sha512, data) }
fn sha512t256(view List<u8> data) : List<u8> { hash(Hash.Sha512t256, data) }

fn be32(*u8 p, int i) : u32 unsafe {
    (u32(p[i]) << 24) | (u32(p[i + 1]) << 16) | (u32(p[i + 2]) << 8) | u32(p[i + 3])
}

fn be64(*u8 p, int i) : u64 unsafe { (u64(be32(p, i)) << 32) | u64(be32(p, i + 4)) }

fn putBe32(*u8 p, int i, u32 v) unsafe {
    p[i] = u8.wrap(v >> 24);
    p[i + 1] = u8.wrap(v >> 16);
    p[i + 2] = u8.wrap(v >> 8);
    p[i + 3] = u8.wrap(v);
}

fn putBe64(*u8 p, int i, u64 v) unsafe {
    putBe32(p, i, u32.wrap(v >> 32));
    putBe32(p, i + 4, u32.wrap(v));
}

// sha1Blocks is SHA-1's compression function over count 64-byte blocks.
@noinline
fn sha1Blocks(*u32 st, *u8 data, int count) unsafe {
    var [80]u32 w;
    var p = data;
    var left = count;
    while left > 0 {
        for t in 0..16 { w[t] = be32(p, t * 4); }
        for t in 16..80 {
            let x = w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16];
            w[t] = (x << 1) | (x >> 31);
        }
        var a = st[0];
        var b = st[1];
        var c = st[2];
        var d = st[3];
        var e = st[4];
        for t in 0..20 {
            let x = ((a << 5) | (a >> 27)) + (d ^ (b & (c ^ d))) + e + 0x5a827999 + w[t];
            e = d;
            d = c;
            c = (b << 30) | (b >> 2);
            b = a;
            a = x;
        }
        for t in 20..40 {
            let x = ((a << 5) | (a >> 27)) + (b ^ c ^ d) + e + 0x6ed9eba1 + w[t];
            e = d;
            d = c;
            c = (b << 30) | (b >> 2);
            b = a;
            a = x;
        }
        for t in 40..60 {
            let x = ((a << 5) | (a >> 27)) + ((b & c) | (d & (b | c))) + e + 0x8f1bbcdc + w[t];
            e = d;
            d = c;
            c = (b << 30) | (b >> 2);
            b = a;
            a = x;
        }
        for t in 60..80 {
            let x = ((a << 5) | (a >> 27)) + (b ^ c ^ d) + e + 0xca62c1d6 + w[t];
            e = d;
            d = c;
            c = (b << 30) | (b >> 2);
            b = a;
            a = x;
        }
        st[0] += a;
        st[1] += b;
        st[2] += c;
        st[3] += d;
        st[4] += e;
        p = mem.offset(p, 64);
        left -= 1;
    }
}
