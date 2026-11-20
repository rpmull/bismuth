// HMAC (RFC 2104), HKDF (RFC 5869), PBKDF2 (RFC 8018) and a constant-time
// compare, over any of the hashes.

// Hmac computes an HMAC incrementally, like Hasher. A key longer than the
// hash's block is hashed first, as the RFC says.
struct Hmac {
    priv Hasher inner;   // keyed with key ^ ipad
    priv Hasher outer;   // keyed with key ^ opad

    fn new(Hash algo, view List<u8> key) : Hmac unsafe { Hmac.newRaw(algo, key.asSlice().data(), key.len) }

    // newRaw is new for the n bytes at key. Not inlined: its block-sized
    // loops would be unrolled into every caller.
    @noinline
    unsafe fn newRaw(Hash algo, *u8 key, int n) : Hmac {
        let bs = algo.blockSize();
        var [128]u8 k;
        let kp = mem.cast<u8>(mem.addr(k));
        if n > bs {
            var h = Hasher.new(algo);
            ref h.updateRaw(key, n);
            ref h.finishInto(kp);
        } else if n > 0 {
            core.memcpy(kp, key, n);
        }
        for i in 0..bs { k[i] = k[i] ^ 0x36; }
        var inner = Hasher.new(algo);
        ref inner.updateRaw(kp, bs);
        for i in 0..bs { k[i] = k[i] ^ 0x6a; }   // 0x36 ^ 0x5c
        var outer = Hasher.new(algo);
        ref outer.updateRaw(kp, bs);
        core.memset(kp, 0, 128);
        Hmac { inner: inner, outer: outer }
    }

    fn algo(view self) : Hash { self.inner.algo() }

    fn update(ref self, view List<u8> data) { ref self.inner.update(data); }

    fn updateStr(ref self, view str s) { ref self.inner.updateStr(s); }

    unsafe fn updateRaw(ref self, *u8 p, int n) { ref self.inner.updateRaw(p, n); }

    // finish returns the MAC of everything given so far; the Hmac can go on.
    fn finish(self) : List<u8> unsafe {
        let size = self.inner.algo().size();
        let out = mem.alloc<u8>(size);
        ref self.finishInto(out);
        List<u8>.fromRaw(out, size, size)
    }

    // finishInto writes the MAC (algo().size() bytes) to out and spends the
    // Hmac.
    unsafe fn finishInto(ref self, *u8 out) {
        var [64]u8 d;
        let dp = mem.cast<u8>(mem.addr(d));
        ref self.inner.finishInto(dp);
        ref self.outer.updateRaw(dp, self.inner.algo().size());
        ref self.outer.finishInto(out);
    }
}

// hmac returns the HMAC of data under key with algo.
fn hmac(Hash algo, view List<u8> key, view List<u8> data) : List<u8> {
    var m = Hmac.new(algo, key);
    ref m.update(data);
    m.finish()
}

// hkdfExtract is HKDF's first step: a pseudorandom key (algo.size() bytes)
// from secret input keying material and an optional salt.
fn hkdfExtract(Hash algo, view List<u8> secret, view List<u8> salt) : List<u8> { hmac(algo, salt, secret) }

// hkdfExpand is HKDF's second step: length bytes of output keying material
// from a pseudorandom key and context info. length is at most
// 255 * algo.size().
fn hkdfExpand(Hash algo, view List<u8> prk, view List<u8> info, int length) : List<u8> ! CryptoError unsafe {
    let size = algo.size();
    if length < 0 || length > 255 * size { return CryptoError.Invalid("hkdf: length {length} is outside 0..={255 * size}"); }
    let base = Hmac.new(algo, prk);
    var out = List<u8>.withCapacity(length);
    var [64]u8 t;
    let tp = mem.cast<u8>(mem.addr(t));
    var i = 1;
    while out.len < length {
        var m = base;
        if i > 1 { ref m.updateRaw(tp, size); }
        ref m.update(info);
        var u8 ctr = u8.wrap(i);
        ref m.updateRaw(mem.addr(ctr), 1);
        ref m.finishInto(tp);
        let take = min(size, length - out.len);
        for j in 0..take { ref out.push(t[j]); }
        i += 1;
    }
    out
}

// hkdf derives length bytes of keying material from a secret, a salt and
// context info (RFC 5869): hkdfExpand(hkdfExtract(secret, salt), info).
fn hkdf(Hash algo, view List<u8> secret, view List<u8> salt, view List<u8> info, int length) : List<u8> ! CryptoError {
    hkdfExpand(algo, hkdfExtract(algo, secret, salt), info, length)
}

// pbkdf2 derives length bytes from a password and salt with iterations
// rounds of HMAC (PBKDF2, RFC 8018). Choose iterations as high as the
// application can afford.
fn pbkdf2(Hash algo, view List<u8> password, view List<u8> salt, int iterations, int length) : List<u8> ! CryptoError unsafe {
    if iterations < 1 { return CryptoError.Invalid("pbkdf2: iterations must be at least 1, not {iterations}"); }
    if length < 0 { return CryptoError.Invalid("pbkdf2: negative length {length}"); }
    let size = algo.size();
    let base = Hmac.new(algo, password);
    var out = List<u8>.withCapacity(length);
    var [64]u8 u;
    var [64]u8 t;
    let up = mem.cast<u8>(mem.addr(u));
    var inner = base.inner;
    var outer = base.outer;
    var u32 block = 1;
    while out.len < length {
        var m = base;
        ref m.update(salt);
        var [4]u8 ctr;
        let cp = mem.cast<u8>(mem.addr(ctr));
        putBe32(cp, 0, block);
        ref m.updateRaw(cp, 4);
        ref m.finishInto(up);
        t = u;
        var j = 1;
        while j < iterations {
            // u = HMAC(password, u), from the keyed states without copying buffers
            ref inner.restartFrom(base.inner);
            ref inner.updateRaw(up, size);
            ref inner.finishInto(up);
            ref outer.restartFrom(base.outer);
            ref outer.updateRaw(up, size);
            ref outer.finishInto(up);
            for x in 0..size { t[x] = t[x] ^ u[x]; }
            j += 1;
        }
        let take = min(size, length - out.len);
        for x in 0..take { ref out.push(t[x]); }
        block += 1;
    }
    out
}

// constantTimeEqual reports whether a and b hold the same bytes, taking
// the same time wherever they differ, for comparing MACs and tokens. Only
// the lengths leak.
fn constantTimeEqual(view List<u8> a, view List<u8> b) : bool unsafe {
    if a.len != b.len { return false; }
    let pa = a.asSlice().data();
    let pb = b.asSlice().data();
    var u8 acc = 0;
    var i = 0;
    while i < a.len {
        acc = acc | (pa[i] ^ pb[i]);
        i += 1;
    }
    acc == 0
}
