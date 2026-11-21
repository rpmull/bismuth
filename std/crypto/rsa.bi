// RSA signature verification (RFC 8017): PKCS#1 v1.5 and PSS with SHA-256,
// SHA-384 or SHA-512 (and SHA-1 or SHA-224 for old PKCS#1 v1.5
// signatures), on public keys of 1024 to 16384 bits. Only public data is
// involved, so the arithmetic need not be constant-time; it is Montgomery
// multiplication over 32-bit limbs.
//
//   let key = crypto.RsaPublicKey.parsePkcs1(der)?;             // or PublicKey.parseSpki
//   let ok = key.verifyPkcs1v15(crypto.Hash.Sha256, message, sig);
//   let ok2 = key.verifyPss(crypto.Hash.Sha256, message, sig);   // salt as long as the hash

// PSS_SALT_HASH asks verifyPss for a salt as long as the digest (TLS 1.3,
// JWS); PSS_SALT_ANY accepts any salt length.
const PSS_SALT_HASH = -2;
const PSS_SALT_ANY = -1;

// RsaPublicKey is a modulus n and public exponent e, with the constants
// that make verification fast.
struct RsaPublicKey {
    priv List<u64> n;     // 32-bit limbs, least significant first
    priv u64 e;
    priv int bits;
    priv u64 n0inv;       // -1/n mod 2^32
    priv List<u64> r2;    // R^2 mod n, R = 2^(32 limbs)

    // new makes a key from the big-endian modulus and exponent. The
    // modulus must be odd and 1024 to 16384 bits; the exponent odd, at
    // least 3 and below 2^63.
    fn new(view List<u8> modulus, view List<u8> exponent) : RsaPublicKey ! CryptoError unsafe {
        let mag = stripZeros(modulus);
        let bits = bitLen(mag);
        if bits < 1024 || bits > 16384 { return CryptoError.Invalid("rsa: a {bits}-bit modulus is outside 1024..16384 bits"); }
        if (mag[mag.len() - 1] & 1) == 0 { return CryptoError.Invalid("rsa: even modulus"); }
        let ex = stripZeros(exponent);
        if ex.len() > 8 || (ex.len() == 8 && ex[0] >= 0x80) { return CryptoError.Invalid("rsa: exponent too large"); }
        var u64 e = 0;
        for b in ex { e = (e << 8) | u64(b); }
        if e < 3 || (e & 1) == 0 { return CryptoError.Invalid("rsa: bad exponent {e}"); }
        let k = (bits + 31) / 32;
        var n = List<u64>.withCapacity(k);
        for i in 0..k { ref n.push(0); }
        let ml = mag.len();
        for i in 0..ml { n[i / 4] = n[i / 4] | (u64(mag[ml - 1 - i]) << u64((i % 4) * 8)); }
        // -1/n mod 2^32 by Newton's iteration: x = x (2 - n x)
        let n0 = n[0];
        var u64 x = 1;
        for i in 0..5 { x = (x * (2 - n0 * x)) & 0xffffffff; }
        let n0inv = (0 - x) & 0xffffffff;
        // R^2 mod n by doubling 1 a total of 64 k times
        var r = List<u64>.withCapacity(k);
        for i in 0..k { ref r.push(0); }
        r[0] = 1;
        let rp = r.asSlice().data();
        let np = n.asSlice().data();
        for i in 0..64 * k {
            var u64 c = 0;
            for j in 0..k {
                let v = (rp[j] << 1) | c;
                rp[j] = v & 0xffffffff;
                c = v >> 32;
            }
            if c != 0 || natCmp(rp, np, k) >= 0 { natSub(rp, np, k); }
        }
        RsaPublicKey { n: n, e: e, bits: bits, n0inv: n0inv, r2: r }
    }

    // bits is the modulus length in bits; size the signature length in
    // bytes.
    fn bits(view self) : int { self.bits }
    fn size(view self) : int { (self.bits + 7) / 8 }

    fn exponent(view self) : u64 { self.e }

    // modulus is n as big-endian bytes.
    fn modulus(view self) : List<u8> unsafe {
        let k = self.size();
        let out = mem.alloc<u8>(k);
        natToBe(self.n.asSlice().data(), self.n.len(), out, k);
        List<u8>.fromRaw(out, k, k)
    }

    // exponentBytes is e as big-endian bytes, without leading zeros.
    fn exponentBytes(view self) : List<u8> {
        var out = List<u8>();
        var i = 7;
        while i >= 0 {
            let b = u8.wrap(self.e >> u64(i * 8));
            if b != 0 || out.len() > 0 { ref out.push(b); }
            i -= 1;
        }
        out
    }

    // publicOp is sig^e mod n as size() big-endian bytes, or null when the
    // signature is not a number below n of the right length.
    priv fn publicOp(view self, view List<u8> sig) : List<u8>? unsafe {
        let size = self.size();
        if sig.len() != size { return null; }
        let k = self.n.len();
        let np = self.n.asSlice().data();
        let sp = mem.alloc<u64>(k * 5 + 2);
        defer mem.free(mem.cast<u8>(sp));
        let s = sp;
        let x = mem.offset(sp, k);
        let y = mem.offset(sp, 2 * k);
        let t = mem.offset(sp, 3 * k);    // k + 2 scratch limbs
        natFromBe(dataOf(sig), size, s, k);
        if natCmp(s, np, k) >= 0 { return null; }
        // to Montgomery form, then square and multiply over e's bits
        let r2 = self.r2.asSlice().data();
        natMontMul(s, r2, np, self.n0inv, k, t, x);       // x = s R
        core.memcpy(mem.cast<u8>(y), mem.cast<u8>(x), k * 8);
        var top = 63;
        while ((self.e >> u64(top)) & 1) == 0 { top -= 1; }
        var i = top - 1;
        while i >= 0 {
            natMontMul(y, y, np, self.n0inv, k, t, y);
            if ((self.e >> u64(i)) & 1) == 1 { natMontMul(y, x, np, self.n0inv, k, t, y); }
            i -= 1;
        }
        // out of Montgomery form: multiply by 1
        for j in 0..k { x[j] = 0; }
        x[0] = 1;
        natMontMul(y, x, np, self.n0inv, k, t, y);
        let out = mem.alloc<u8>(size);
        natToBe(y, k, out, size);
        List<u8>.fromRaw(out, size, size)
    }

    // verifyPkcs1v15 reports whether sig is an RSASSA-PKCS1-v1_5 signature
    // of message hashed with h.
    fn verifyPkcs1v15(view self, Hash h, view List<u8> message, view List<u8> sig) : bool {
        self.verifyPkcs1v15Digest(h, hash(h, message), sig)
    }

    // verifyPkcs1v15Digest is verifyPkcs1v15 for a digest computed by the
    // caller. The expected encoding is built and compared whole.
    fn verifyPkcs1v15Digest(view self, Hash h, view List<u8> digest, view List<u8> sig) : bool {
        if digest.len() != h.size() { return false; }
        let em = self.publicOp(sig);
        if em == null { return false; }
        let prefix = digestInfoPrefix(h);
        let size = self.size();
        let tlen = prefix.len() + digest.len();
        if size < tlen + 11 { return false; }
        var want = List<u8>.withCapacity(size);
        ref want.push(0);
        ref want.push(1);
        for i in 0..size - tlen - 3 { ref want.push(0xff); }
        ref want.push(0);
        ref want.append(prefix);
        ref want.append(digest);
        constantTimeEqual(em, want)
    }

    // verifyPss reports whether sig is an RSASSA-PSS signature of message
    // hashed with h, with MGF1 over the same hash. saltLen is the salt's
    // length in bytes, PSS_SALT_HASH (the default: the digest's length)
    // or PSS_SALT_ANY.
    fn verifyPss(view self, Hash h, view List<u8> message, view List<u8> sig, int saltLen = PSS_SALT_HASH) : bool {
        self.verifyPssDigest(h, hash(h, message), sig, saltLen)
    }

    // verifyPssDigest is verifyPss for a digest computed by the caller.
    fn verifyPssDigest(view self, Hash h, view List<u8> digest, view List<u8> sig, int saltLen = PSS_SALT_HASH) : bool {
        let hlen = h.size();
        if digest.len() != hlen { return false; }
        let m = self.publicOp(sig);
        if m == null { return false; }
        // EM is emLen = ceil((bits - 1) / 8) bytes; a longer m must start
        // with a zero byte
        let emBits = self.bits - 1;
        let emLen = (emBits + 7) / 8;
        let skip = m.len() - emLen;
        for i in 0..skip { if m[i] != 0 { return false; } }
        let em = m.asSlice().sub(skip, m.len()).toList();
        let sLen = saltLen == PSS_SALT_HASH ? hlen : saltLen;
        if emLen < hlen + 2 || (sLen >= 0 && emLen < hlen + sLen + 2) { return false; }
        if em[emLen - 1] != 0xbc { return false; }
        let dbLen = emLen - hlen - 1;
        let hh = em.asSlice().sub(dbLen, dbLen + hlen).toList();
        let topBits = 8 * emLen - emBits;
        let topMask = u8.wrap(0xff >> topBits);
        if (em[0] & ~topMask) != 0 { return false; }
        let mask = mgf1(h, hh, dbLen);
        var db = List<u8>.withCapacity(dbLen);
        for i in 0..dbLen { ref db.push(em[i] ^ mask[i]); }
        db[0] = db[0] & topMask;
        // DB = zeros, 0x01, salt
        var i = 0;
        while i < dbLen && db[i] == 0 { i += 1; }
        if i >= dbLen || db[i] != 1 { return false; }
        let salt = db.asSlice().sub(i + 1, dbLen).toList();
        if sLen >= 0 && salt.len() != sLen { return false; }
        var hs = Hasher.new(h);
        var zeros = List<u8>();
        for j in 0..8 { ref zeros.push(0); }
        ref hs.update(zeros);
        ref hs.update(digest);
        ref hs.update(salt);
        constantTimeEqual(hs.finish(), hh)
    }
}

// mgf1 is MGF1 (RFC 8017 B.2.1): length bytes from seed with hash h.
fn mgf1(Hash h, view List<u8> seed, int length) : List<u8> unsafe {
    var out = List<u8>.withCapacity(length + h.size());
    var u32 counter = 0;
    while out.len() < length {
        var hs = Hasher.new(h);
        ref hs.update(seed);
        var [4]u8 c;
        let cp = mem.cast<u8>(mem.addr(c));
        putBe32(cp, 0, counter);
        ref hs.updateRaw(cp, 4);
        ref out.append(hs.finish());
        counter += 1;
    }
    ref out.truncate(length);
    out
}

// digestInfoPrefix is the DER of DigestInfo up to the digest itself, for
// PKCS#1 v1.5.
fn digestInfoPrefix(Hash h) : List<u8> {
    let hexText = match h {
        Sha1 => "3021300906052b0e03021a05000414",
        Sha224 => "302d300d06096086480165030402040500041c",
        Sha256 => "3031300d060960864801650304020105000420",
        Sha384 => "3041300d060960864801650304020205000430",
        Sha512 => "3051300d060960864801650304020305000440",
        Sha512t256 => "3031300d060960864801650304020605000420",
    };
    var out = List<u8>();
    var i = 0;
    while i < hexText.len() {
        ref out.push(u8.wrap(hexNibble(hexText.byteAt(i)) * 16 + hexNibble(hexText.byteAt(i + 1))));
        i += 2;
    }
    out
}

fn hexNibble(u8 c) : int { c <= 57 ? int(c) - 48 : int(c) - 87 }

// stripZeros drops leading zero bytes.
fn stripZeros(view List<u8> b) : List<u8> {
    var i = 0;
    while i < b.len() && b[i] == 0 { i += 1; }
    b.asSlice().sub(i, b.len()).toList()
}

// bitLen is the length in bits of a big-endian number without leading
// zero bytes.
fn bitLen(view List<u8> b) : int {
    if b.len() == 0 { return 0; }
    var top = b[0];
    var bits = 0;
    while top != 0 {
        bits += 1;
        top = top >> 1;
    }
    (b.len() - 1) * 8 + bits
}

// natFromBe reads n big-endian bytes at p into k limbs at x.
fn natFromBe(*u8 p, int n, *u64 x, int k) unsafe {
    for j in 0..k { x[j] = 0; }
    for i in 0..n {
        let limb = i / 4;
        if limb < k { x[limb] = x[limb] | (u64(p[n - 1 - i]) << u64((i % 4) * 8)); }
    }
}

// natToBe writes k limbs at x as n big-endian bytes at p.
fn natToBe(*u64 x, int k, *u8 p, int n) unsafe {
    for i in 0..n {
        let limb = i / 4;
        p[n - 1 - i] = limb < k ? u8.wrap(x[limb] >> u64((i % 4) * 8)) : 0;
    }
}

// natCmp compares k-limb numbers: -1, 0 or 1.
fn natCmp(*u64 a, *u64 b, int k) : int unsafe {
    var i = k - 1;
    while i >= 0 {
        if a[i] != b[i] { return a[i] < b[i] ? -1 : 1; }
        i -= 1;
    }
    0
}

// natSub is a -= b over k limbs, dropping the final borrow.
fn natSub(*u64 a, *u64 b, int k) unsafe {
    var u64 borrow = 0;
    for j in 0..k {
        let d = a[j] - b[j] - borrow;
        a[j] = d & 0xffffffff;
        borrow = d >> 63;
    }
}

// natMontMul writes a b / R mod n to out (which may be a or b), for a and
// b below n, with k + 2 scratch limbs at t.
fn natMontMul(*u64 a, *u64 b, *u64 n, u64 n0inv, int k, *u64 t, *u64 out) unsafe {
    for j in 0..k + 2 { t[j] = 0; }
    for i in 0..k {
        let bi = b[i];
        var u64 c = 0;
        for j in 0..k {
            let x = t[j] + a[j] * bi + c;
            t[j] = x & 0xffffffff;
            c = x >> 32;
        }
        var x = t[k] + c;
        t[k] = x & 0xffffffff;
        t[k + 1] = x >> 32;
        let q = (t[0] * n0inv) & 0xffffffff;
        x = t[0] + q * n[0];
        c = x >> 32;
        for j in 1..k {
            x = t[j] + q * n[j] + c;
            t[j - 1] = x & 0xffffffff;
            c = x >> 32;
        }
        x = t[k] + c;
        t[k - 1] = x & 0xffffffff;
        t[k] = t[k + 1] + (x >> 32);
    }
    if t[k] != 0 || natCmp(t, n, k) >= 0 { natSub(t, n, k); }
    core.memcpy(mem.cast<u8>(out), mem.cast<u8>(t), k * 8);
}
