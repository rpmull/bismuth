// RSA signatures (RFC 8017): PKCS#1 v1.5 and PSS with SHA-256, SHA-384 or
// SHA-512 (and SHA-1 or SHA-224 for old PKCS#1 v1.5 signatures).
// Verification takes public keys of 1024 to 16384 bits and need not be
// constant-time. Signing (RsaPrivateKey, from a PKCS#1 or PKCS#8 key) uses
// the Chinese remainder theorem with constant-time Montgomery arithmetic
// and fixed-window exponentiation, and checks every signature with the
// public key before returning it, so a fault cannot leak a factor. All
// arithmetic is over 32-bit limbs; there is no key generation.
//
//   let key = crypto.RsaPublicKey.parsePkcs1(der)?;             // or PublicKey.parseSpki
//   let ok = key.verifyPkcs1v15(crypto.Hash.Sha256, message, sig);
//   let ok2 = key.verifyPss(crypto.Hash.Sha256, message, sig);   // salt as long as the hash
//   let sig2 = privateKey.signPss(crypto.Hash.Sha256, message)?;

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
        // R mod n (the Montgomery form of 1): 2^(bits - 1) is below n, and
        // at most 32 doublings take it to R = 2^(32 k)
        var r = List<u64>.withCapacity(k);
        for i in 0..k { ref r.push(0); }
        r[(bits - 1) / 32] = u64(1) << u64((bits - 1) % 32);
        let rp = r.asSlice().data();
        let np = n.asSlice().data();
        for i in 0..32 * k - bits + 1 { natDoubleMod(rp, np, k); }
        // R^2 mod n is the Montgomery form of 2^(32 k): square and
        // multiply over the bits of 32 k, a multiplication by 2 being a
        // doubling, in a dozen Montgomery products instead of 64 k
        // doublings
        let rbits = 32 * k;
        var top = 0;
        while (rbits >> (top + 1)) != 0 { top += 1; }
        let t = mem.alloc<u64>(k + 2);
        defer mem.free(mem.cast<u8>(t));
        var i = top;
        while i >= 0 {
            natMontMul(rp, rp, np, n0inv, k, t, rp);
            if ((rbits >> i) & 1) == 1 { natDoubleMod(rp, np, k); }
            i -= 1;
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

// natDoubleMod is x = 2 x mod n over k limbs, for x below n.
fn natDoubleMod(*u64 x, *u64 n, int k) unsafe {
    var u64 c = 0;
    for j in 0..k {
        let v = (x[j] << 1) | c;
        x[j] = v & 0xffffffff;
        c = v >> 32;
    }
    if c != 0 || natCmp(x, n, k) >= 0 { natSub(x, n, k); }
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

// ---------------------------------------------------------------- private keys

// RsaPrime is one prime factor of a private key with what exponentiation
// modulo it needs: the private exponent reduced mod (prime - 1).
struct RsaPrime {
    List<u64> m;          // the prime, 32-bit limbs
    u64 m0inv;
    List<u64> r2;         // R^2 mod m
    List<u8> exp;         // d mod (m - 1), big-endian, its length kept
}

// rsaPrime prepares a prime and its CRT exponent, or null when the prime
// is even or too small.
fn rsaPrime(view List<u8> prime, view List<u8> exp) : RsaPrime? unsafe {
    let mag = stripZeros(prime);
    if mag.len() < 32 || (mag[mag.len() - 1] & 1) == 0 { return null; }
    let k = (mag.len() + 3) / 4;
    var m = List<u64>.withCapacity(k);
    for i in 0..k { ref m.push(0); }
    natFromBe(dataOf(mag), mag.len(), m.asSlice().data(), k);
    if natCmpLen(stripZeros(exp), mag) >= 0 { return null; }
    let n0 = m[0];
    var u64 x = 1;
    for i in 0..5 { x = (x * (2 - n0 * x)) & 0xffffffff; }
    var r = List<u64>.withCapacity(k);
    for i in 0..k { ref r.push(0); }
    r[0] = 1;
    let rp = r.asSlice().data();
    let mp = m.asSlice().data();
    for i in 0..64 * k {
        var u64 c = 0;
        for j in 0..k {
            let v = (rp[j] << 1) | c;
            rp[j] = v & 0xffffffff;
            c = v >> 32;
        }
        if c != 0 || natCmp(rp, mp, k) >= 0 { natSub(rp, mp, k); }
    }
    RsaPrime { m: m, m0inv: (0 - x) & 0xffffffff, r2: r, exp: exp }
}

// natCmpLen compares two big-endian magnitudes without leading zeros.
fn natCmpLen(view List<u8> a, view List<u8> b) : int {
    if a.len() != b.len() { return a.len() < b.len() ? -1 : 1; }
    for i in 0..a.len() {
        if a[i] != b[i] { return a[i] < b[i] ? -1 : 1; }
    }
    0
}

// natMontMulCt is natMontMul with the final subtraction done by masking,
// for secret operands.
fn natMontMulCt(*u64 a, *u64 b, *u64 n, u64 n0inv, int k, *u64 t, *u64 out) unsafe {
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
    // out = t - n when t >= n, without branching on which
    var u64 borrow = 0;
    for j in 0..k {
        let d = t[j] - n[j] - borrow;
        out[j] = d & 0xffffffff;
        borrow = d >> 63;
    }
    let keepT = 0 - ((t[k] | (borrow ^ 1)) ^ 1);
    for j in 0..k { out[j] = out[j] ^ ((out[j] ^ t[j]) & keepT); }
}

// natModAddCt is a + b mod n for a and b below n, into out, in constant
// time; t is k scratch limbs.
fn natModAddCt(*u64 a, *u64 b, *u64 n, int k, *u64 t, *u64 out) unsafe {
    var u64 c = 0;
    for j in 0..k {
        let x = a[j] + b[j] + c;
        t[j] = x & 0xffffffff;
        c = x >> 32;
    }
    var u64 borrow = 0;
    for j in 0..k {
        let d = t[j] - n[j] - borrow;
        out[j] = d & 0xffffffff;
        borrow = d >> 63;
    }
    let keepT = 0 - ((c | (borrow ^ 1)) ^ 1);
    for j in 0..k { out[j] = out[j] ^ ((out[j] ^ t[j]) & keepT); }
}

// natModSubCt is a - b mod n for a and b below n, into out.
fn natModSubCt(*u64 a, *u64 b, *u64 n, int k, *u64 out) unsafe {
    var u64 borrow = 0;
    for j in 0..k {
        let d = a[j] - b[j] - borrow;
        out[j] = d & 0xffffffff;
        borrow = d >> 63;
    }
    let mask = 0 - borrow;
    var u64 c = 0;
    for j in 0..k {
        let x = out[j] + (n[j] & mask) + c;
        out[j] = x & 0xffffffff;
        c = x >> 32;
    }
}

// rsaReduceMont reduces the kx-limb x modulo the prime, in Montgomery form
// (x R mod m), into out: Horner's rule over k-limb chunks, top first.
fn rsaReduceMont(view RsaPrime pr, *u64 x, int kx, *u64 scratch, *u64 out) unsafe {
    let k = pr.m.len();
    let m = pr.m.asSlice().data();
    let r2 = pr.r2.asSlice().data();
    let chunk = scratch;
    let a = mem.offset(scratch, k);
    let b = mem.offset(scratch, 2 * k);
    let t = mem.offset(scratch, 3 * k);    // k + 2
    for j in 0..k { out[j] = 0; }
    var top = (kx + k - 1) / k - 1;
    while top >= 0 {
        for j in 0..k {
            let i = top * k + j;
            chunk[j] = i < kx ? x[i] : 0;
        }
        natMontMulCt(out, r2, m, pr.m0inv, k, t, a);       // acc R^2 = (acc R) R
        natMontMulCt(chunk, r2, m, pr.m0inv, k, t, b);     // chunk R
        natModAddCt(a, b, m, k, t, out);
        top -= 1;
    }
}

// rsaExpMont raises base (Montgomery form) to the prime's CRT exponent
// with fixed 4-bit windows and constant-time table reads, leaving the
// result in Montgomery form in out.
fn rsaExpMont(view RsaPrime pr, *u64 base, *u64 out) unsafe {
    let k = pr.m.len();
    let m = pr.m.asSlice().data();
    let table = mem.alloc<u64>(16 * k + 2 * k + 2);
    defer mem.free(mem.cast<u8>(table));
    let sel = mem.offset(table, 16 * k);
    let t = mem.offset(table, 17 * k);
    // table[0] = R mod m (one), table[i] = base^i
    for j in 0..k { sel[j] = 0; }
    sel[0] = 1;
    natMontMulCt(sel, pr.r2.asSlice().data(), m, pr.m0inv, k, t, table);
    core.memcpy(mem.cast<u8>(mem.offset(table, k)), mem.cast<u8>(base), k * 8);
    for i in 2..16 { natMontMulCt(mem.offset(table, (i - 1) * k), base, m, pr.m0inv, k, t, mem.offset(table, i * k)); }
    core.memcpy(mem.cast<u8>(out), mem.cast<u8>(table), k * 8);
    let e = pr.exp;
    for byte in 0..e.len() {
        for half in 0..2 {
            for s in 0..4 { natMontMulCt(out, out, m, pr.m0inv, k, t, out); }
            let w = half == 0 ? u64(e[byte] >> 4) : u64(e[byte] & 15);
            for j in 0..k { sel[j] = 0; }
            for i in 0..16 {
                let mask = 0 - ctEq64(w, u64(i));
                let row = mem.offset(table, i * k);
                for j in 0..k { sel[j] = sel[j] | (row[j] & mask); }
            }
            natMontMulCt(out, sel, m, pr.m0inv, k, t, out);
        }
    }
    wipe(mem.cast<u8>(table), (16 * k + 2 * k + 2) * 8);
}

// RsaPrivateKey is an RSA key pair from its PKCS#1 encoding; it signs
// with the Chinese remainder theorem in constant time, and checks each
// signature with the public key before returning it.
struct RsaPrivateKey {
    priv RsaPublicKey pub;
    priv List<List<u8>> parts;   // n, e, d, p, q, dp, dq, qinv as encoded
    priv RsaPrime p;
    priv RsaPrime q;
    priv List<u64> qinv;         // q^-1 mod p, p's limb count
    priv List<u64> qlimbs;

    // fromParts builds a key from the eight PKCS#1 integers (big-endian):
    // n, e, d, p, q, d mod (p - 1), d mod (q - 1), q^-1 mod p. The parts
    // are checked to fit together.
    fn fromParts(view List<List<u8>> parts) : RsaPrivateKey ! CryptoError unsafe {
        if parts.len() != 8 { return CryptoError.Invalid("rsa: a private key has 8 parts, not {parts.len()}"); }
        let pub = RsaPublicKey.new(parts[0], parts[1])?;
        let pp = rsaPrime(parts[3], parts[5]);
        let qq = rsaPrime(parts[4], parts[6]);
        if pp == null || qq == null { return CryptoError.Invalid("rsa: bad prime factors"); }
        // n = p q
        let kp = pp.m.len();
        let kq = qq.m.len();
        let prod = mem.alloc<u64>(kp + kq);
        defer mem.free(mem.cast<u8>(prod));
        natMul(pp.m.asSlice().data(), kp, qq.m.asSlice().data(), kq, prod);
        let kn = pub.n.len();
        var same = true;
        for i in 0..max(kn, kp + kq) {
            let a = i < kn ? pub.n[i] : 0;
            let b = i < kp + kq ? prod[i] : 0;
            if a != b { same = false; }
        }
        if !same { return CryptoError.Invalid("rsa: n is not p q"); }
        let qi = stripZeros(parts[7]);
        if natCmpLen(qi, stripZeros(parts[3])) >= 0 { return CryptoError.Invalid("rsa: q^-1 mod p out of range"); }
        var qinv = List<u64>.withCapacity(kp);
        for i in 0..kp { ref qinv.push(0); }
        natFromBe(dataOf(qi), qi.len(), qinv.asSlice().data(), kp);
        // q qinv = 1 mod p
        let kmax = max(kp, kq);
        let work = mem.alloc<u64>(kp + kq + 7 * kmax + 4);
        defer mem.free(mem.cast<u8>(work));
        let qq2 = mem.offset(work, kp + kq);
        let sc = mem.offset(qq2, kmax);
        let one = mem.offset(sc, 4 * kmax + 2);
        let t = mem.offset(one, kmax);
        natMul(qinv.asSlice().data(), kp, qq.m.asSlice().data(), kq, work);
        rsaReduceMont(pp, work, kp + kq, sc, qq2);
        for j in 0..kmax { one[j] = 0; }
        one[0] = 1;
        natMontMulCt(qq2, one, pp.m.asSlice().data(), pp.m0inv, kp, t, qq2);
        var isOne = qq2[0] == 1;
        for j in 1..kp { if qq2[j] != 0 { isOne = false; } }
        if !isOne { return CryptoError.Invalid("rsa: q^-1 mod p is wrong"); }
        var copy = List<List<u8>>();
        for part in parts { ref copy.push(part); }
        RsaPrivateKey { pub: pub, parts: copy, p: pp, q: qq, qinv: qinv, qlimbs: qq.m }
    }

    fn publicKey(view self) : RsaPublicKey { self.pub }
    fn bits(view self) : int { self.pub.bits() }
    fn size(view self) : int { self.pub.size() }

    // privateOp is m^d mod n for the size()-byte message representative
    // em, by CRT, checked against the public key; null if em is not below
    // n or the check fails.
    priv fn privateOp(view self, view List<u8> em) : List<u8>? unsafe {
        let size = self.size();
        let kn = self.pub.n.len();
        let kp = self.p.m.len();
        let kq = self.q.m.len();
        let kmax = max(kp, kq);
        // c: kn; m1, m2, h, diff, one: kmax each; t: kmax + 2;
        // scratch for rsaReduceMont: 4 kmax + 2; prod: kp + kq
        let total = kn + 5 * kmax + (kmax + 2) + (4 * kmax + 2) + kp + kq;
        let buf = mem.alloc<u64>(total);
        defer mem.free(mem.cast<u8>(buf));
        let c = buf;
        let m1 = mem.offset(c, kn);
        let m2 = mem.offset(m1, kmax);
        let h = mem.offset(m2, kmax);
        let diff = mem.offset(h, kmax);
        let one = mem.offset(diff, kmax);
        let t = mem.offset(one, kmax);
        let scratch = mem.offset(t, kmax + 2);
        let prod = mem.offset(scratch, 4 * kmax + 2);
        natFromBe(dataOf(em), size, c, kn);
        if natCmp(c, self.pub.n.asSlice().data(), kn) >= 0 { return null; }
        let pm = self.p.m.asSlice().data();
        let qm = self.q.m.asSlice().data();
        // m1 = c^dp mod p and m2 = c^dq mod q, in Montgomery form
        rsaReduceMont(self.p, c, kn, scratch, h);
        rsaExpMont(self.p, h, m1);
        rsaReduceMont(self.q, c, kn, scratch, h);
        rsaExpMont(self.q, h, m2);
        // m2 out of Montgomery form: below q
        for j in 0..kmax { one[j] = 0; }
        one[0] = 1;
        natMontMulCt(m2, one, qm, self.q.m0inv, kq, t, m2);
        // h = qinv (m1 - m2) mod p: R m2 mod p, the difference in
        // Montgomery form, then times the plain qinv
        rsaReduceMont(self.p, m2, kq, scratch, h);
        natModSubCt(m1, h, pm, kp, diff);
        natMontMulCt(diff, self.qinv.asSlice().data(), pm, self.p.m0inv, kp, t, h);
        // m = m2 + h q, below n
        natMul(h, kp, qm, kq, prod);
        var u64 carry = 0;
        for j in 0..kp + kq {
            let x = prod[j] + (j < kq ? m2[j] : 0) + carry;
            prod[j] = x & 0xffffffff;
            carry = x >> 32;
        }
        let out = mem.alloc<u8>(size);
        natToBe(prod, kp + kq, out, size);
        let sig = List<u8>.fromRaw(out, size, size);
        wipe(mem.cast<u8>(buf), total * 8);
        // a fault in the computation must not leak a factor: check it
        let back = self.pub.publicOp(sig);
        if back == null || !constantTimeEqual(back, em) { return null; }
        sig
    }

    // signPkcs1v15 signs message hashed with h, RSASSA-PKCS1-v1_5.
    fn signPkcs1v15(view self, Hash h, view List<u8> message) : List<u8> ! CryptoError {
        self.signPkcs1v15Digest(h, hash(h, message))
    }

    // signPkcs1v15Digest signs a digest computed by the caller.
    fn signPkcs1v15Digest(view self, Hash h, view List<u8> digest) : List<u8> ! CryptoError {
        if digest.len() != h.size() { return CryptoError.Invalid("rsa: a {h.name()} digest is {h.size()} bytes, not {digest.len()}"); }
        let prefix = digestInfoPrefix(h);
        let size = self.size();
        let tlen = prefix.len() + digest.len();
        if size < tlen + 11 { return CryptoError.Invalid("rsa: key too small for {h.name()}"); }
        var em = List<u8>.withCapacity(size);
        ref em.push(0);
        ref em.push(1);
        for i in 0..size - tlen - 3 { ref em.push(0xff); }
        ref em.push(0);
        ref em.append(prefix);
        ref em.append(digest);
        let sig = self.privateOp(em);
        if sig == null { return CryptoError.Invalid("rsa: the signature did not verify (a fault or a bad key)"); }
        sig
    }

    // signPss signs message hashed with h, RSASSA-PSS with MGF1 over h and
    // a random salt as long as the digest (what TLS 1.3 requires).
    fn signPss(view self, Hash h, view List<u8> message) : List<u8> ! CryptoError {
        self.signPssDigest(h, hash(h, message))
    }

    // signPssDigest signs a digest computed by the caller.
    fn signPssDigest(view self, Hash h, view List<u8> digest) : List<u8> ! CryptoError {
        let hlen = h.size();
        if digest.len() != hlen { return CryptoError.Invalid("rsa: a {h.name()} digest is {hlen} bytes, not {digest.len()}"); }
        let emBits = self.bits() - 1;
        let emLen = (emBits + 7) / 8;
        if emLen < 2 * hlen + 2 { return CryptoError.Invalid("rsa: key too small for PSS with {h.name()}"); }
        let salt = randomBytes(hlen)?;
        var hs = Hasher.new(h);
        var zeros = List<u8>();
        for j in 0..8 { ref zeros.push(0); }
        ref hs.update(zeros);
        ref hs.update(digest);
        ref hs.update(salt);
        let hh = hs.finish();
        let dbLen = emLen - hlen - 1;
        var db = List<u8>.withCapacity(dbLen);
        for i in 0..dbLen - hlen - 1 { ref db.push(0); }
        ref db.push(1);
        ref db.append(salt);
        let mask = mgf1(h, hh, dbLen);
        for i in 0..dbLen { db[i] = db[i] ^ mask[i]; }
        db[0] = db[0] & u8.wrap(0xff >> (8 * emLen - emBits));
        var em = List<u8>.withCapacity(self.size());
        for i in 0..self.size() - emLen { ref em.push(0); }
        ref em.append(db);
        ref em.append(hh);
        ref em.push(0xbc);
        let sig = self.privateOp(em);
        if sig == null { return CryptoError.Invalid("rsa: the signature did not verify (a fault or a bad key)"); }
        sig
    }
}

// natMul writes the (ka + kb)-limb product of a and b to out.
fn natMul(*u64 a, int ka, *u64 b, int kb, *u64 out) unsafe {
    for j in 0..ka + kb { out[j] = 0; }
    for i in 0..ka {
        var u64 c = 0;
        let ai = a[i];
        for j in 0..kb {
            let x = out[i + j] + ai * b[j] + c;
            out[i + j] = x & 0xffffffff;
            c = x >> 32;
        }
        out[i + kb] = c;
    }
}
