// NIST P-256 (secp256r1): ECDSA with SHA-256 (FIPS 186-5, with RFC 6979's
// deterministic nonces), ECDH, and SEC1 public key encodings. Field and
// scalar arithmetic is 256-bit Montgomery (mont.bi) and the point
// formulas are Renes, Costello and Batina's complete ones for a = -3, so
// there are no special cases to branch on: private keys, nonces and
// shared secrets are handled in constant time.
//
//   let key = crypto.P256Key.generate()?;
//   let sig = key.sign(message);                              // r || s, 64 bytes
//   let ok = key.publicKey().verify(message, sig);
//   let peer = crypto.P256PublicKey.decode(theirBytes)?;      // SEC1, 33 or 65 bytes
//   let shared = key.sharedSecret(peer)?;                     // 32 bytes

fn fpModulus() : Modulus {
    Modulus {
        m: u256Of(0xffffffff, 0xffffffff, 0xffffffff, 0, 0, 0, 1, 0xffffffff),
        m0inv: 1,
        r2: u256Of(0x300, 0x0, 0xffffff00, 0xfffffbff, 0xfffffeff, 0xffffffff, 0xfffffdff, 0x4ff),
    }
}

fn fnModulus() : Modulus {
    Modulus {
        m: u256Of(0xfc632551, 0xf3b9cac2, 0xa7179e84, 0xbce6faad, 0xffffffff, 0xffffffff, 0, 0xffffffff),
        m0inv: 0x1c8aaee00bc4f,
        r2: u256Of(0xea6dc3ba, 0x845cc0d, 0x2a067d8a, 0x5571bb19, 0x6bec5961, 0x45b2392b, 0xd9561fc2, 0xe12d9559),
    }
}

// The curve's b, and 1, in Montgomery form.
fn fpB() : U256 { u256Of(0x9c4bddfd, 0x89cdf622, 0x8843090d, 0xcf005cca, 0x7212ed6a, 0x5a220abf, 0x48748341, 0xc30061dd) }
fn fpOne() : U256 { u256Of(0x10, 0x0, 0x0, 0xfffffff0, 0xffffffff, 0xffffffff, 0xffffffef, 0xf) }

// fpSqN is a squared n times.
fn fpSqN(view U256 a, int n) : U256 {
    var r = fpSq(a);
    for i in 1..n { r = fpSq(r); }
    r
}

// fpInv is 1/a (a^(p-2)), 0 for 0: 255 squarings and 12 multiplications
// (an addition chain from github.com/mmcloughlin/addchain, as in Go's
// crypto/internal/fips140/nistec).
fn fpInv(view U256 a) : U256 {
    let x11 = fpMul(fpSq(a), a);                    // a^0b11
    let x111 = fpMul(fpSq(x11), a);
    let x111111 = fpMul(fpSqN(x111, 3), x111);
    let x12 = fpMul(fpSqN(x111111, 6), x111111);    // a^(2^12 - 1)
    let x15 = fpMul(fpSqN(x12, 3), x111);
    let x16 = fpMul(fpSq(x15), a);
    let x32 = fpMul(fpSqN(x16, 16), x16);
    let i53 = fpSqN(x32, 15);
    let x47 = fpMul(i53, x15);
    let i263 = fpSqN(fpMul(fpSqN(fpMul(fpSqN(i53, 17), a), 143), x47), 47);
    fpMul(fpSqN(fpMul(x47, i263), 2), a)
}

// P256Point is a point in projective coordinates (X : Y : Z), x = X/Z and
// y = Y/Z, each in Montgomery form; the identity is (0 : 1 : 0).
struct P256Point {
    U256 x;
    U256 y;
    U256 z;
}

fn p256Identity() : P256Point { P256Point { x: u256Zero(), y: fpOne(), z: u256Zero() } }

fn p256Generator() : P256Point {
    P256Point {
        x: u256Of(0x8a9143c1, 0x9e730d41, 0xfedb6017, 0x5ba95fc4, 0x76225107, 0x9fb732b7, 0x53755c66, 0x8905f76b),
        y: u256Of(0xe95560a8, 0xdf25357c, 0xa19e45cd, 0xb4ab8e43, 0xd21f3258, 0x2e88688d, 0x5885d855, 0x571ff18a),
        z: fpOne(),
    }
}

// p256Add is p + q for any points, the identity and p == q included
// (Renes, Costello, Batina 2015, algorithm 4).
fn p256Add(view P256Point p, view P256Point q) : P256Point {
    let b = fpB();
    var t0 = fpMul(p.x, q.x);
    var t1 = fpMul(p.y, q.y);
    var t2 = fpMul(p.z, q.z);
    var t3 = fpAdd(p.x, p.y);
    var t4 = fpAdd(q.x, q.y);
    t3 = fpMul(t3, t4);
    t4 = fpAdd(t0, t1);
    t3 = fpSub(t3, t4);
    t4 = fpAdd(p.y, p.z);
    var x3 = fpAdd(q.y, q.z);
    t4 = fpMul(t4, x3);
    x3 = fpAdd(t1, t2);
    t4 = fpSub(t4, x3);
    x3 = fpAdd(p.x, p.z);
    var y3 = fpAdd(q.x, q.z);
    x3 = fpMul(x3, y3);
    y3 = fpAdd(t0, t2);
    y3 = fpSub(x3, y3);
    var z3 = fpMul(b, t2);
    x3 = fpSub(y3, z3);
    z3 = fpAdd(x3, x3);
    x3 = fpAdd(x3, z3);
    z3 = fpSub(t1, x3);
    x3 = fpAdd(t1, x3);
    y3 = fpMul(b, y3);
    t1 = fpAdd(t2, t2);
    t2 = fpAdd(t1, t2);
    y3 = fpSub(y3, t2);
    y3 = fpSub(y3, t0);
    t1 = fpAdd(y3, y3);
    y3 = fpAdd(t1, y3);
    t1 = fpAdd(t0, t0);
    t0 = fpAdd(t1, t0);
    t0 = fpSub(t0, t2);
    t1 = fpMul(t4, y3);
    t2 = fpMul(t0, y3);
    y3 = fpMul(x3, z3);
    y3 = fpAdd(y3, t2);
    x3 = fpMul(t3, x3);
    x3 = fpSub(x3, t1);
    z3 = fpMul(t4, z3);
    t1 = fpMul(t3, t0);
    z3 = fpAdd(z3, t1);
    P256Point { x: x3, y: y3, z: z3 }
}

// p256Double is 2p (algorithm 6).
fn p256Double(view P256Point p) : P256Point {
    let b = fpB();
    var t0 = fpSq(p.x);
    let t1 = fpSq(p.y);
    var t2 = fpSq(p.z);
    var t3 = fpMul(p.x, p.y);
    t3 = fpAdd(t3, t3);
    var z3 = fpMul(p.x, p.z);
    z3 = fpAdd(z3, z3);
    var y3 = fpMul(b, t2);
    y3 = fpSub(y3, z3);
    var x3 = fpAdd(y3, y3);
    y3 = fpAdd(x3, y3);
    x3 = fpSub(t1, y3);
    y3 = fpAdd(t1, y3);
    y3 = fpMul(x3, y3);
    x3 = fpMul(x3, t3);
    t3 = fpAdd(t2, t2);
    t2 = fpAdd(t2, t3);
    z3 = fpMul(b, z3);
    z3 = fpSub(z3, t2);
    z3 = fpSub(z3, t0);
    t3 = fpAdd(z3, z3);
    z3 = fpAdd(z3, t3);
    t3 = fpAdd(t0, t0);
    t0 = fpAdd(t3, t0);
    t0 = fpSub(t0, t2);
    t0 = fpMul(t0, z3);
    y3 = fpAdd(y3, t0);
    t0 = fpMul(p.y, p.z);
    t0 = fpAdd(t0, t0);
    z3 = fpMul(t0, z3);
    x3 = fpSub(x3, z3);
    z3 = fpMul(t0, t1);
    z3 = fpAdd(z3, z3);
    z3 = fpAdd(z3, z3);
    P256Point { x: x3, y: y3, z: z3 }
}

fn p256Cmov(ref P256Point r, view P256Point p, u64 bit) {
    r.x = u256Select(r.x, p.x, bit);
    r.y = u256Select(r.y, p.y, bit);
    r.z = u256Select(r.z, p.z, bit);
}

// p256Select is table[d - 1] for d in 1..15, or the identity for 0, read
// without indexing on d.
fn p256Select(*P256Point table, u64 d) : P256Point unsafe {
    var r = p256Identity();
    for j in 0..15 { p256Cmov(ref r, table[j], ctEq64(d, u64(j + 1))); }
    r
}

// p256BaseTable is 64 rows of 15 points: row i holds 1..15 times 16^i G.
// Built on first use; two threads racing here both write the same
// values.
fn p256BaseTable() : *P256Point unsafe {
    let t = mem.cast<P256Point>(core.static<[960]P256Point>("crypto.p256.base"));
    let ready = mem.cast<int>(core.static<[1]int>("crypto.p256.baseReady"));
    if core.atomicLoad(ready) != 0 { return t; }
    var row = p256Generator();
    for i in 0..64 {
        var p = row;
        for j in 0..15 {
            t[i * 15 + j] = p;
            p = p256Add(p, row);
        }
        row = p;    // 16 times the row's point
    }
    core.atomicStore(ready, 1);
    t
}

// p256ScalarBaseMult is k G for a scalar k below 2^256: 64 additions of
// table entries, in constant time (without the table, 115 KB, where memory
// is small).
fn p256ScalarBaseMult(view U256 k) : P256Point unsafe {
    if core.smallMemory() { return p256ScalarMult(k, p256Generator()); }
    let table = p256BaseTable();
    var acc = p256Identity();
    for i in 0..64 {
        let d = (k.v[i / 13] >> u64((i % 13) * 4)) & 15;
        acc = p256Add(acc, p256Select(mem.offset(table, i * 15), d));
    }
    acc
}

// p256ScalarMult is k p for a scalar k below 2^256, in constant time:
// fixed 4-bit windows over a table of 1..15 times p.
fn p256ScalarMult(view U256 k, view P256Point p) : P256Point unsafe {
    var [15]P256Point tt;
    let table = mem.cast<P256Point>(mem.addr(tt));
    table[0] = p;
    for j in 1..15 { table[j] = p256Add(table[j - 1], p); }
    var acc = p256Identity();
    var i = 63;
    while i >= 0 {
        acc = p256Double(p256Double(p256Double(p256Double(acc))));
        let d = (k.v[i / 13] >> u64((i % 13) * 4)) & 15;
        acc = p256Add(acc, p256Select(table, d));
        i -= 1;
    }
    acc
}

// p256Affine is (x, y) as plain values; the identity gives (0, 0) with
// ok 0.
fn p256Affine(view P256Point p) : (U256, U256, u64) {
    let md = fpModulus();
    let zi = fpInv(p.z);
    let x = fromMont(fpMul(p.x, zi), md);
    let y = fromMont(fpMul(p.y, zi), md);
    (x, y, 1 ^ u256IsZero(p.z))
}

// p256OnCurve reports whether the plain values x and y (below p) satisfy
// y^2 = x^3 - 3x + b.
fn p256OnCurve(view U256 x, view U256 y) : bool {
    let md = fpModulus();
    let xm = toMont(x, md);
    let ym = toMont(y, md);
    let rhs = p256Rhs(xm);
    u256Eq(fpSq(ym), rhs) == 1
}

// p256Rhs is x^3 - 3x + b for x in Montgomery form.
fn p256Rhs(view U256 xm) : U256 {
    let x3 = fpMul(fpSq(xm), xm);
    let three = fpAdd(fpAdd(xm, xm), xm);
    fpAdd(fpSub(x3, three), fpB())
}

// ---------------------------------------------------------------- keys

// P256PublicKey is a point on P-256 other than the identity.
struct P256PublicKey {
    priv U256 x;    // affine, plain
    priv U256 y;

    // decode reads a SEC1 point: 0x04, x, y (65 bytes) or 0x02/0x03 and x
    // (33 bytes, compressed). The point must be on the curve.
    fn decode(view List<u8> data) : P256PublicKey ! CryptoError unsafe {
        let md = fpModulus();
        let p = dataOf(data);
        if data.len == 65 && p[0] == 4 {
            let x = u256FromBe(mem.offset(p, 1));
            let y = u256FromBe(mem.offset(p, 33));
            if u256Lt(x, md.m) == 0 || u256Lt(y, md.m) == 0 || !p256OnCurve(x, y) {
                return CryptoError.Encoding("p256: the point is not on the curve");
            }
            return P256PublicKey { x: x, y: y };
        }
        if data.len == 33 && (p[0] == 2 || p[0] == 3) {
            let x = u256FromBe(mem.offset(p, 1));
            if u256Lt(x, md.m) == 0 { return CryptoError.Encoding("p256: x is not below p"); }
            let rhs = p256Rhs(toMont(x, md));
            // p = 3 mod 4: the square root is rhs^((p + 1) / 4)
            let e = u256Of(0, 0, 0x40000000, 0, 0, 0x40000000, 0xc0000000, 0x3fffffff);
            let ym = montPow(rhs, e, md);
            if u256Eq(fpSq(ym), rhs) == 0 { return CryptoError.Encoding("p256: x is not on the curve"); }
            var y = fromMont(ym, md);
            if (y.v[0] & 1) != u64(p[0] & 1) { y = modNeg(y, md); }
            return P256PublicKey { x: x, y: y };
        }
        CryptoError.Encoding("p256: a SEC1 point is 33 or 65 bytes starting 02, 03 or 04, not {data.len} bytes")
    }

    // encode is the uncompressed SEC1 form: 0x04, x, y (65 bytes).
    fn encode(view self) : List<u8> unsafe {
        let out = mem.alloc<u8>(65);
        out[0] = 4;
        u256ToBe(self.x, mem.offset(out, 1));
        u256ToBe(self.y, mem.offset(out, 33));
        List<u8>.fromRaw(out, 65, 65)
    }

    // encodeCompressed is the compressed SEC1 form: 0x02 or 0x03 (y's
    // parity), then x (33 bytes).
    fn encodeCompressed(view self) : List<u8> unsafe {
        let out = mem.alloc<u8>(33);
        out[0] = u8.wrap(2 + (self.y.v[0] & 1));
        u256ToBe(self.x, mem.offset(out, 1));
        List<u8>.fromRaw(out, 33, 33)
    }

    priv fn point(view self) : P256Point {
        let md = fpModulus();
        P256Point { x: toMont(self.x, md), y: toMont(self.y, md), z: fpOne() }
    }

    // verify reports whether sig (r and s, 32 bytes each, big-endian) is
    // this key's ECDSA signature of message hashed with SHA-256.
    fn verify(view self, view List<u8> message, view List<u8> sig) : bool { self.verifyDigest(sha256(message), sig) }

    // verifyDigest is verify for a 32-byte SHA-256 digest computed by
    // the caller (a longer digest is truncated to its first 32 bytes).
    fn verifyDigest(view self, view List<u8> digest, view List<u8> sig) : bool unsafe {
        if sig.len != 64 { return false; }
        let nm = fnModulus();
        let r = u256FromBe(dataOf(sig));
        let s = u256FromBe(mem.offset(dataOf(sig), 32));
        if u256IsZero(r) == 1 || u256IsZero(s) == 1 || u256Lt(r, nm.m) == 0 || u256Lt(s, nm.m) == 0 { return false; }
        let e = digestScalar(digest);
        let sm = toMont(s, nm);
        let w = montPow(sm, modSub(nm.m, u256Small(2), nm), nm);   // 1/s, Montgomery form
        let u1 = montMul(e, w, nm);                                    // plain e w
        let u2 = montMul(r, w, nm);
        let pt = p256Add(p256ScalarBaseMult(u1), p256ScalarMult(u2, self.point()));
        let (x, y, ok) = p256Affine(pt);
        if ok == 0 { return false; }
        // x mod n, x below p < 2n
        let xn = modReduceOnce(x, nm.m);
        u256Eq(xn, r) == 1
    }
}

// digestScalar is the leftmost 256 bits of a digest as an integer mod n
// (shorter digests are taken whole).
fn digestScalar(view List<u8> digest) : U256 unsafe {
    var [32]u8 buf;
    let bp = mem.cast<u8>(mem.addr(buf));
    let n = min(digest.len, 32);
    core.memset(bp, 0, 32);
    core.memcpy(mem.offset(bp, 32 - n), dataOf(digest), n);
    modReduceOnce(u256FromBe(bp), fnModulus().m)
}

// P256Key is a private key: a scalar d in 1..n-1, with its public point.
struct P256Key {
    priv U256 d;
    priv P256PublicKey pub;

    // fromBytes takes a 32-byte big-endian private scalar, which must be
    // in 1..n-1.
    fn fromBytes(view List<u8> key) : P256Key ! CryptoError unsafe {
        if key.len != 32 { return CryptoError.Invalid("p256: private key is {key.len} bytes, not 32"); }
        let d = u256FromBe(dataOf(key));
        if u256IsZero(d) == 1 || u256Lt(d, fnModulus().m) == 0 { return CryptoError.Invalid("p256: private key is not in 1..n-1"); }
        let (x, y, ok) = p256Affine(p256ScalarBaseMult(d));
        P256Key { d: d, pub: P256PublicKey { x: x, y: y } }
    }

    // generate makes a new key from the OS's secure random generator.
    fn generate() : P256Key ! CryptoError {
        loop {
            let k = P256Key.fromBytes(randomBytes(32)?);
            if k.isOk() { return k; }
        }
    }

    // bytes is the 32-byte big-endian private scalar.
    fn bytes(view self) : List<u8> unsafe {
        let out = mem.alloc<u8>(32);
        u256ToBe(self.d, out);
        List<u8>.fromRaw(out, 32, 32)
    }

    fn publicKey(view self) : P256PublicKey { self.pub }

    // sign returns the ECDSA signature of message hashed with SHA-256, as
    // r and s (32 bytes each, big-endian), with the nonce derived from the
    // key and digest (RFC 6979).
    fn sign(view self, view List<u8> message) : List<u8> { self.signDigest(sha256(message)) }

    // signDigest is sign for a SHA-256 digest computed by the caller.
    fn signDigest(view self, view List<u8> digest) : List<u8> unsafe {
        let nm = fnModulus();
        let e = digestScalar(digest);
        var [32]u8 xb;
        var [32]u8 hb;
        let xp = mem.cast<u8>(mem.addr(xb));
        let hp = mem.cast<u8>(mem.addr(hb));
        u256ToBe(self.d, xp);
        u256ToBe(e, hp);
        var gen = Rfc6979.new(xp, hp);
        wipe(xp, 32);
        loop {
            let k = ref gen.next();
            let (rx, ry, ok) = p256Affine(p256ScalarBaseMult(k));
            let r = modReduceOnce(rx, nm.m);
            if u256IsZero(r) == 1 { continue; }
            // s = (e + r d) / k
            let km = toMont(k, nm);
            let kinv = montPow(km, modSub(nm.m, u256Small(2), nm), nm);   // 1/k, Montgomery form
            let rd = montMul(toMont(r, nm), self.d, nm);                    // plain r d
            let s = montMul(kinv, modAdd(e, rd, nm), nm);                   // plain (e + r d) / k
            if u256IsZero(s) == 1 { continue; }
            let out = mem.alloc<u8>(64);
            u256ToBe(r, out);
            u256ToBe(s, mem.offset(out, 32));
            return List<u8>.fromRaw(out, 64, 64);
        }
    }

    // sharedSecret is ECDH: the 32-byte x-coordinate of d times the peer's
    // point.
    fn sharedSecret(view self, view P256PublicKey peer) : List<u8> ! CryptoError unsafe {
        let (x, y, ok) = p256Affine(p256ScalarMult(self.d, peer.point()));
        if ok == 0 { return CryptoError.Invalid("p256: the shared point is the identity"); }
        let out = mem.alloc<u8>(32);
        u256ToBe(x, out);
        List<u8>.fromRaw(out, 32, 32)
    }
}

// Rfc6979 generates ECDSA nonces for P-256 with HMAC-SHA-256 (RFC 6979,
// section 3.2), from the private key and the digest, both 32 bytes.
struct Rfc6979 {
    priv [32]u8 k;
    priv [32]u8 v;
    priv bool first;

    unsafe fn new(*u8 x, *u8 h) : Rfc6979 {
        var [32]u8 k;
        let [32]u8 v = [1; 32];
        var g = Rfc6979 { k: k, v: v, first: true };
        ref g.rekey(0, x, h);
        ref g.rekey(1, x, h);
        g
    }

    // rekey is K = HMAC_K(V || sep || x || h), V = HMAC_K(V); with a null
    // x, K = HMAC_K(V || 0x00).
    priv unsafe fn rekey(ref self, u8 sep, *u8 x, *u8 h) {
        let kp = mem.cast<u8>(mem.addr(self.k));
        let vp = mem.cast<u8>(mem.addr(self.v));
        var m = Hmac.newRaw(Hash.Sha256, kp, 32);
        ref m.updateRaw(vp, 32);
        var s = sep;
        ref m.updateRaw(mem.addr(s), 1);
        if x != mem.null<u8>() {
            ref m.updateRaw(x, 32);
            ref m.updateRaw(h, 32);
        }
        ref m.finishInto(kp);
        var m2 = Hmac.newRaw(Hash.Sha256, kp, 32);
        ref m2.updateRaw(vp, 32);
        ref m2.finishInto(vp);
    }

    // next is the next candidate nonce in 1..n-1.
    unsafe fn next(ref self) : U256 {
        let kp = mem.cast<u8>(mem.addr(self.k));
        let vp = mem.cast<u8>(mem.addr(self.v));
        let nm = fnModulus();
        loop {
            if !self.first { ref self.rekey(0, mem.null<u8>(), mem.null<u8>()); }
            self.first = false;
            var m = Hmac.newRaw(Hash.Sha256, kp, 32);
            ref m.updateRaw(vp, 32);
            ref m.finishInto(vp);
            let k = u256FromBe(vp);
            if u256IsZero(k) == 0 && u256Lt(k, nm.m) == 1 { return k; }
        }
    }
}
