// Ed25519 signatures (RFC 8032): keys from a 32-byte seed, deterministic
// signing, strict verification, and the Ed25519ph and Ed25519ctx
// variants. Signing and key generation run in constant time; verification
// handles only public data.
//
//   let key = crypto.Ed25519Key.generate()?;
//   let sig = key.sign(message);                          // 64 bytes
//   let ok = crypto.ed25519Verify(key.publicKey(), message, sig);
//
// minisign signs the BLAKE2b-512 digest of a file with plain Ed25519, so
// its verification is ed25519Verify(pub, crypto.blake2b(file), sig).

// The curve -x^2 + y^2 = 1 + d x^2 y^2 over GF(2^255 - 19), in extended
// coordinates (X : Y : Z : T) with x = X/Z, y = Y/Z, xy = T/Z.
struct GeP3 {
    Fe x;
    Fe y;
    Fe z;
    Fe t;
}

// GeP1P1 is a sum or double before its final multiplications:
// x = X/Z, y = Y/T.
struct GeP1P1 {
    Fe x;
    Fe y;
    Fe z;
    Fe t;
}

// GeP2 is projective (X : Y : Z), enough for doubling.
struct GeP2 {
    Fe x;
    Fe y;
    Fe z;
}

// GeCached is a point ready to be added: (Y + X, Y - X, Z, 2dT).
struct GeCached {
    Fe yPlusX;
    Fe yMinusX;
    Fe z;
    Fe t2d;
}

fn edD() : Fe { Fe { v0: 0x34dca135978a3, v1: 0x1a8283b156ebd, v2: 0x5e7a26001c029, v3: 0x739c663a03cbb, v4: 0x52036cee2b6ff } }

fn edD2() : Fe { Fe { v0: 0x69b9426b2f159, v1: 0x35050762add7a, v2: 0x3cf44c0038052, v3: 0x6738cc7407977, v4: 0x2406d9dc56dff } }

fn edSqrtM1() : Fe { Fe { v0: 0x61b274a0ea0b0, v1: 0xd5a5fc8f189d, v2: 0x7ef5e9cbd0c60, v3: 0x78595a6804c9e, v4: 0x2b8324804fc1d } }

fn geIdentity() : GeP3 { GeP3 { x: feZero(), y: feOne(), z: feOne(), t: feZero() } }

fn geCachedIdentity() : GeCached { GeCached { yPlusX: feOne(), yMinusX: feOne(), z: feOne(), t2d: feZero() } }

fn geToCached(view GeP3 p) : GeCached {
    GeCached { yPlusX: feAdd(p.y, p.x), yMinusX: feSub(p.y, p.x), z: p.z, t2d: feMul(p.t, edD2()) }
}

fn geToP2(view GeP3 p) : GeP2 { GeP2 { x: p.x, y: p.y, z: p.z } }

fn geP1P1ToP3(view GeP1P1 r) : GeP3 {
    GeP3 { x: feMul(r.x, r.t), y: feMul(r.y, r.z), z: feMul(r.z, r.t), t: feMul(r.x, r.y) }
}

fn geP1P1ToP2(view GeP1P1 r) : GeP2 { GeP2 { x: feMul(r.x, r.t), y: feMul(r.y, r.z), z: feMul(r.z, r.t) } }

// geAdd is p + q (add-2008-hwcd-3).
fn geAdd(view GeP3 p, view GeCached q) : GeP1P1 {
    let a = feMul(feAdd(p.y, p.x), q.yPlusX);
    let b = feMul(feSub(p.y, p.x), q.yMinusX);
    let c = feMul(q.t2d, p.t);
    let zz = feMul(p.z, q.z);
    let d = feAdd(zz, zz);
    GeP1P1 { x: feSub(a, b), y: feAdd(a, b), z: feAdd(d, c), t: feSub(d, c) }
}

// geSub is p - q.
fn geSub(view GeP3 p, view GeCached q) : GeP1P1 {
    let a = feMul(feAdd(p.y, p.x), q.yMinusX);
    let b = feMul(feSub(p.y, p.x), q.yPlusX);
    let c = feMul(q.t2d, p.t);
    let zz = feMul(p.z, q.z);
    let d = feAdd(zz, zz);
    GeP1P1 { x: feSub(a, b), y: feAdd(a, b), z: feSub(d, c), t: feAdd(d, c) }
}

// geDbl is 2p (dbl-2008-hwcd).
fn geDbl(view GeP2 p) : GeP1P1 {
    let xx = feSq(p.x);
    let yy = feSq(p.y);
    let zz2 = feSq2(p.z);
    let xy = feSq(feAdd(p.x, p.y));
    let y = feAdd(yy, xx);
    let z = feSub(yy, xx);
    GeP1P1 { x: feSub(xy, y), y: y, z: z, t: feSub(zz2, z) }
}

fn geDouble(view GeP3 p) : GeP3 { geP1P1ToP3(geDbl(geToP2(p))) }

fn geAddP3(view GeP3 p, view GeP3 q) : GeP3 { geP1P1ToP3(geAdd(p, geToCached(q))) }

fn geNeg(view GeP3 p) : GeP3 { GeP3 { x: feNeg(p.x), y: p.y, z: p.z, t: feNeg(p.t) } }

fn geCachedCmov(ref GeCached t, view GeCached u, i64 b) {
    feCmov(ref t.yPlusX, u.yPlusX, b);
    feCmov(ref t.yMinusX, u.yMinusX, b);
    feCmov(ref t.z, u.z, b);
    feCmov(ref t.t2d, u.t2d, b);
}

// geSelect is the cached point b * table[0] (table holding 1..8 times a
// point) for a digit b in -8..8, read without indexing on b.
fn geSelect(*GeCached table, i64 b) : GeCached unsafe {
    let neg = (b >> 63) & 1;
    let babs = b - ((0 - neg) & b) * 2;
    var t = geCachedIdentity();
    for j in 0..8 { geCachedCmov(ref t, table[j], i64.wrap(ctEq64(u64.wrap(babs), u64(j + 1)))); }
    let minus = GeCached { yPlusX: t.yMinusX, yMinusX: t.yPlusX, z: t.z, t2d: feNeg(t.t2d) };
    geCachedCmov(ref t, minus, neg);
    t
}

// geToBytes is the 32-byte encoding: y, with x's sign in the top bit.
fn geToBytes(view GeP3 p, *u8 s) unsafe {
    let zi = feInvert(p.z);
    let x = feMul(p.x, zi);
    let y = feMul(p.y, zi);
    feToBytes(y, s);
    s[31] = s[31] ^ u8.wrap(feIsNegative(x) << 7);
}

// geFromBytes decodes a point strictly: y must be below p and x = 0 must
// not come with the sign bit set. Variable time: points are public.
fn geFromBytes(*u8 s) : GeP3? unsafe {
    // y < p: the low 255 bits are not in p..2^255-1, which all have
    // y[1..31] at their maximum and y[0] >= 0xed
    var high = true;
    for i in 1..31 { if s[i] != 0xff { high = false; } }
    if high && (s[31] & 0x7f) == 0x7f && s[0] >= 0xed { return null; }
    let y = feFromBytes(s);
    let z = feOne();
    let yy = feSq(y);
    let u = feSub(yy, z);                       // y^2 - 1
    let v = feAdd(feMul(yy, edD()), z);         // d y^2 + 1
    let v3 = feMul(feSq(v), v);
    var x = feMul(feMul(feSq(v3), v), u);       // u v^7
    x = fePow22523(x);
    x = feMul(feMul(x, v3), u);                 // u v^3 (u v^7)^((p-5)/8)
    let vxx = feMul(feSq(x), v);
    if feIsZero(feSub(vxx, u)) == 0 {
        if feIsZero(feAdd(vxx, u)) == 0 { return null; }
        x = feMul(x, edSqrtM1());
    }
    let sign = i64(s[31] >> 7);
    if feIsZero(x) == 1 && sign == 1 { return null; }
    if feIsNegative(x) != sign { x = feNeg(x); }
    GeP3 { x: x, y: y, z: z, t: feMul(x, y) }
}

fn geBase() : GeP3 unsafe {
    var [32]u8 by = [0x66; 32];
    by[0] = 0x58;
    let base = geFromBytes(mem.cast<u8>(mem.addr(by)));    // y = 4/5, x positive
    if base == null { panic("ed25519: the base point does not decode"); }
    base
}

// geBaseTable is 32 rows of 8 cached points: row i holds 1..8 times
// 256^i B. Built on first use; two threads racing here both write the
// same values.
fn geBaseTable() : *GeCached unsafe {
    let t = mem.cast<GeCached>(core.static<[256]GeCached>("crypto.ed25519.base"));
    let ready = mem.cast<int>(core.static<[1]int>("crypto.ed25519.baseReady"));
    if core.atomicLoad(ready) != 0 { return t; }
    var row = geBase();
    for i in 0..32 {
        var p = row;
        for j in 0..8 {
            t[i * 8 + j] = geToCached(p);
            p = geAddP3(p, row);
        }
        // row * 256
        for k in 0..8 { row = geDouble(row); }
    }
    core.atomicStore(ready, 1);
    t
}

// scalarDigits writes the 32-byte scalar a (below 2^255) as 64 signed
// radix-16 digits in -8..8 to e.
fn scalarDigits(*u8 a, *i64 e) unsafe {
    for i in 0..32 {
        e[2 * i] = i64(a[i] & 15);
        e[2 * i + 1] = i64(a[i] >> 4);
    }
    var i64 carry = 0;
    for i in 0..63 {
        e[i] += carry;
        carry = (e[i] + 8) >> 4;
        e[i] -= carry << 4;
    }
    e[63] += carry;
}

// geScalarMultBase is a * B for a 32-byte little-endian scalar a below
// 2^255, in constant time (without the table, 40 KB, where memory is
// small).
fn geScalarMultBase(*u8 a) : GeP3 unsafe {
    if core.smallMemory() { return geScalarMult(a, geBase()); }
    let table = geBaseTable();
    var [64]i64 e;
    let ep = mem.cast<i64>(mem.addr(e));
    scalarDigits(a, ep);
    var h = geIdentity();
    var i = 1;
    while i < 64 {
        h = geP1P1ToP3(geAdd(h, geSelect(mem.offset(table, (i / 2) * 8), e[i])));
        i += 2;
    }
    var r = geDbl(geToP2(h));
    r = geDbl(geP1P1ToP2(r));
    r = geDbl(geP1P1ToP2(r));
    r = geDbl(geP1P1ToP2(r));
    h = geP1P1ToP3(r);
    i = 0;
    while i < 64 {
        h = geP1P1ToP3(geAdd(h, geSelect(mem.offset(table, (i / 2) * 8), e[i])));
        i += 2;
    }
    for j in 0..64 { e[j] = 0; }
    h
}

// geScalarMult is a * p for a 32-byte little-endian scalar a below 2^255,
// in constant time: signed 4-bit windows over a table of 1..8 times p.
fn geScalarMult(*u8 a, view GeP3 p) : GeP3 unsafe {
    var [8]GeCached tt;
    let table = mem.cast<GeCached>(mem.addr(tt));
    var q = p;
    for j in 0..8 {
        table[j] = geToCached(q);
        q = geAddP3(q, p);
    }
    var [64]i64 e;
    let ep = mem.cast<i64>(mem.addr(e));
    scalarDigits(a, ep);
    var h = geIdentity();
    var i = 63;
    while i >= 0 {
        var r = geDbl(geToP2(h));
        r = geDbl(geP1P1ToP2(r));
        r = geDbl(geP1P1ToP2(r));
        r = geDbl(geP1P1ToP2(r));
        h = geP1P1ToP3(geAdd(geP1P1ToP3(r), geSelect(table, e[i])));
        i -= 1;
    }
    h
}

// geIsSmallOrder reports whether 8p is the identity.
fn geIsSmallOrder(view GeP3 p) : bool {
    let q = geDouble(geDouble(geDouble(p)));
    feIsZero(q.x) == 1
}

// ---------------------------------------------------------------- scalars mod L

// scModulus is the group order L = 2^252 + 27742317777372353535851937790883648493.
fn scModulus() : Modulus {
    Modulus {
        m: u256Of(0x5cf5d3ed, 0x5812631a, 0xa2f79cd6, 0x14def9de, 0, 0, 0, 0x10000000),
        m0inv: 0x51da312547e1b,
        r2: u256Of(0xe952d13b, 0x69f9d265, 0x3c715bea, 0x687604d6, 0xf5be65cb, 0xec73d217, 0x309a3dce, 0x9411b7c),
    }
}

fn scR3() : U256 { u256Of(0x5bbc47ff, 0xd5d6c1e6, 0x3074a06d, 0xd7af6287, 0xec5b6514, 0x65dc6c04, 0x99cec780, 0x30b7735) }

// scReduce64 is the 64-byte little-endian value at p mod L.
fn scReduce64(*u8 p) : U256 unsafe {
    let md = scModulus();
    modReduce512(u256FromLe(p), u256FromLe(mem.offset(p, 32)), md, scR3())
}

// scMulAdd is a * b + c mod L, for a, b and c below L.
fn scMulAdd(view U256 a, view U256 b, view U256 c) : U256 {
    let md = scModulus();
    let ab = montMul(montMul(a, b, md), md.r2, md);   // a b / R * R^2 / R
    modAdd(ab, c, md)
}

// ---------------------------------------------------------------- signatures

const ED25519_DOM2 = "SigEd25519 no Ed25519 collisions";

// Ed25519Key is a private signing key: the 32-byte seed RFC 8032 calls
// the private key, the scalar and prefix hashed from it, and the public
// key.
struct Ed25519Key {
    priv [32]u8 seed;
    priv [32]u8 scalar;   // clamped, reduced mod L, little-endian
    priv [32]u8 prefix;
    priv [32]u8 pub;

    // fromSeed derives the key pair from a 32-byte seed.
    fn fromSeed(view List<u8> seed) : Ed25519Key ! CryptoError unsafe {
        if seed.len != 32 { return CryptoError.Invalid("ed25519: seed is {seed.len} bytes, not 32"); }
        var [32]u8 s;
        core.memcpy(mem.cast<u8>(mem.addr(s)), dataOf(seed), 32);
        var [64]u8 h;
        let hp = mem.cast<u8>(mem.addr(h));
        var hs = Hasher.new(Hash.Sha512);
        ref hs.updateRaw(dataOf(seed), 32);
        ref hs.finishInto(hp);
        h[0] = h[0] & 248;
        h[31] = (h[31] & 63) | 64;
        var [32]u8 a;
        var [32]u8 prefix;
        var [32]u8 pub;
        let ap = mem.cast<u8>(mem.addr(a));
        core.memcpy(mem.cast<u8>(mem.addr(prefix)), mem.offset(hp, 32), 32);
        geToBytes(geScalarMultBase(hp), mem.cast<u8>(mem.addr(pub)));
        // the scalar mod L, for signing's mul-add
        let md = scModulus();
        u256ToLe(fromMont(toMont(u256FromLe(hp), md), md), ap);
        wipe(hp, 64);
        Ed25519Key { seed: s, scalar: a, prefix: prefix, pub: pub }
    }

    // generate makes a new key from the OS's secure random generator.
    fn generate() : Ed25519Key ! CryptoError { Ed25519Key.fromSeed(randomBytes(32)?) }

    // seed is the 32-byte seed, which is what to store.
    fn seed(view self) : List<u8> unsafe { bytesOf(mem.cast<u8>(mem.addr(self.seed)), 32) }

    // publicKey is the 32-byte public key.
    fn publicKey(view self) : List<u8> unsafe { bytesOf(mem.cast<u8>(mem.addr(self.pub)), 32) }

    // sign returns the 64-byte Ed25519 signature of message.
    fn sign(view self, view List<u8> message) : List<u8> unsafe {
        ref self.signRaw(dataOf(message), message.len, mem.null<u8>(), -1)
    }

    // signWithContext is Ed25519ctx: a signature bound to a context of 1
    // to 255 bytes, which verification must name too.
    fn signWithContext(view self, view List<u8> message, view List<u8> context) : List<u8> ! CryptoError unsafe {
        if context.len < 1 || context.len > 255 { return CryptoError.Invalid("ed25519ctx: context is {context.len} bytes, not 1 to 255"); }
        ref self.signDom(dataOf(message), message.len, 0, context)
    }

    // signPrehashed is Ed25519ph: it signs the SHA-512 digest of message,
    // with a context of up to 255 bytes (often empty).
    fn signPrehashed(view self, view List<u8> message, view List<u8> context) : List<u8> ! CryptoError unsafe {
        if context.len > 255 { return CryptoError.Invalid("ed25519ph: context is {context.len} bytes, more than 255"); }
        var [64]u8 d;
        let dp = mem.cast<u8>(mem.addr(d));
        var hs = Hasher.new(Hash.Sha512);
        ref hs.update(message);
        ref hs.finishInto(dp);
        ref self.signDom(dp, 64, 1, context)
    }

    priv unsafe fn signDom(view self, *u8 m, int n, int phflag, view List<u8> context) : List<u8> {
        var [290]u8 dom;
        let dp = mem.cast<u8>(mem.addr(dom));
        core.memcpy(dp, ED25519_DOM2.cstr(), 32);
        dom[32] = u8.wrap(phflag);
        dom[33] = u8.wrap(context.len);
        if context.len > 0 { core.memcpy(mem.offset(dp, 34), dataOf(context), context.len); }
        ref self.signRaw(m, n, dp, 34 + context.len)
    }

    // signRaw signs the n bytes at m, with the dom2 prefix of domLen bytes
    // at dom hashed first (domLen -1: plain Ed25519).
    priv unsafe fn signRaw(view self, *u8 m, int n, *u8 dom, int domLen) : List<u8> {
        var [64]u8 h;
        let hp = mem.cast<u8>(mem.addr(h));
        var hs = Hasher.new(Hash.Sha512);
        if domLen >= 0 { ref hs.updateRaw(dom, domLen); }
        ref hs.updateRaw(mem.cast<u8>(mem.addr(self.prefix)), 32);
        ref hs.updateRaw(m, n);
        ref hs.finishInto(hp);
        let r = scReduce64(hp);
        var [32]u8 rb;
        let rp = mem.cast<u8>(mem.addr(rb));
        u256ToLe(r, rp);
        let out = mem.alloc<u8>(64);
        geToBytes(geScalarMultBase(rp), out);
        ref hs.reset();
        if domLen >= 0 { ref hs.updateRaw(dom, domLen); }
        ref hs.updateRaw(out, 32);
        ref hs.updateRaw(mem.cast<u8>(mem.addr(self.pub)), 32);
        ref hs.updateRaw(m, n);
        ref hs.finishInto(hp);
        let k = scReduce64(hp);
        let s = scMulAdd(k, u256FromLe(mem.cast<u8>(mem.addr(self.scalar))), r);
        u256ToLe(s, mem.offset(out, 32));
        wipe(rp, 32);
        wipe(hp, 64);
        List<u8>.fromRaw(out, 64, 64)
    }
}

// ed25519PublicKey is the 32-byte public key of a 32-byte seed.
fn ed25519PublicKey(view List<u8> seed) : List<u8> ! CryptoError {
    let key = Ed25519Key.fromSeed(seed)?;
    key.publicKey()
}

// ed25519Verify reports whether sig is publicKey's Ed25519 signature of
// message. It is strict: S must be below L, both points must be canonical
// encodings, and a public key of small order is refused; the check is
// [S]B = R + [k]A, without the cofactor.
fn ed25519Verify(view List<u8> publicKey, view List<u8> message, view List<u8> sig) : bool unsafe {
    if publicKey.len != 32 || sig.len != 64 { return false; }
    edVerifyRaw(dataOf(publicKey), dataOf(message), message.len, dataOf(sig), mem.null<u8>(), -1)
}

// ed25519VerifyWithContext checks an Ed25519ctx signature.
fn ed25519VerifyWithContext(view List<u8> publicKey, view List<u8> message, view List<u8> sig, view List<u8> context) : bool unsafe {
    if publicKey.len != 32 || sig.len != 64 || context.len < 1 || context.len > 255 { return false; }
    edVerifyDom(publicKey, dataOf(message), message.len, sig, 0, context)
}

// ed25519VerifyPrehashed checks an Ed25519ph signature of message.
fn ed25519VerifyPrehashed(view List<u8> publicKey, view List<u8> message, view List<u8> sig, view List<u8> context) : bool unsafe {
    if publicKey.len != 32 || sig.len != 64 || context.len > 255 { return false; }
    var [64]u8 d;
    let dp = mem.cast<u8>(mem.addr(d));
    var hs = Hasher.new(Hash.Sha512);
    ref hs.update(message);
    ref hs.finishInto(dp);
    edVerifyDom(publicKey, dp, 64, sig, 1, context)
}

fn edVerifyDom(view List<u8> publicKey, *u8 m, int n, view List<u8> sig, int phflag, view List<u8> context) : bool unsafe {
    var [290]u8 dom;
    let dp = mem.cast<u8>(mem.addr(dom));
    core.memcpy(dp, ED25519_DOM2.cstr(), 32);
    dom[32] = u8.wrap(phflag);
    dom[33] = u8.wrap(context.len);
    if context.len > 0 { core.memcpy(mem.offset(dp, 34), dataOf(context), context.len); }
    edVerifyRaw(dataOf(publicKey), m, n, dataOf(sig), dp, 34 + context.len)
}

fn edVerifyRaw(*u8 pub, *u8 m, int n, *u8 sig, *u8 dom, int domLen) : bool unsafe {
    let md = scModulus();
    let s = u256FromLe(mem.offset(sig, 32));
    if u256Lt(s, md.m) == 0 { return false; }
    let a = geFromBytes(pub);
    if a == null { return false; }
    if geIsSmallOrder(a) { return false; }
    if geFromBytes(sig) == null { return false; }
    var [64]u8 h;
    let hp = mem.cast<u8>(mem.addr(h));
    var hs = Hasher.new(Hash.Sha512);
    if domLen >= 0 { ref hs.updateRaw(dom, domLen); }
    ref hs.updateRaw(sig, 32);
    ref hs.updateRaw(pub, 32);
    ref hs.updateRaw(m, n);
    ref hs.finishInto(hp);
    var [32]u8 kb;
    let kp = mem.cast<u8>(mem.addr(kb));
    u256ToLe(scReduce64(hp), kp);
    // R' = [S]B - [k]A
    let sb = geScalarMultBase(mem.offset(sig, 32));
    let ka = geScalarMult(kp, geNeg(a));
    var [32]u8 rb;
    let rp = mem.cast<u8>(mem.addr(rb));
    geToBytes(geAddP3(sb, ka), rp);
    ctEqualRaw(rp, sig, 32)
}
