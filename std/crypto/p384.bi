// P-384 ECDSA verification (FIPS 186-5), for the certificates that use
// the curve: many CA roots and intermediates (ISRG Root X2, Let's
// Encrypt's E5 to E9, GTS Root R4) sign with P-384 keys. Only public data
// is involved, so the arithmetic is plain (not constant-time) Montgomery
// multiplication over twelve 32-bit limbs, on rsa.bi's natMontMul, with
// Jacobian coordinates and Shamir's trick for u1 G + u2 Q.
//
//   let key = crypto.P384PublicKey.decode(sec1Point)?;
//   let ok = key.verifyDer(crypto.Hash.Sha384, message, derSignature);

import std.encoding.der;

const P384_LIMBS = 12;

// N384 is a number below 2^384 in twelve 32-bit limbs, least significant
// first.
struct N384 {
    [12]u64 v;
}

// Mod384 is a modulus with -1/m mod 2^32 and R^2 mod m (R = 2^384).
struct Mod384 {
    N384 m;
    u64 m0inv;
    N384 r2;
}

fn n384Zero() : N384 {
    var [12]u64 v;
    N384 { v: v }
}

fn n384Small(u64 x) : N384 {
    var r = n384Zero();
    r.v[0] = x;
    r
}

// n384Hex reads 96 big-endian hex digits.
fn n384Hex(str h) : N384 {
    var r = n384Zero();
    for i in 0..96 {
        let c = h.byteAt(95 - i);
        let d = c <= 57 ? u64(c) - 48 : u64(c) - 87;
        r.v[i / 8] = r.v[i / 8] | (d << u64((i % 8) * 4));
    }
    r
}

fn n384FromBe(*u8 p, int n) : N384 unsafe {
    var r = n384Zero();
    natFromBe(p, n, mem.cast<u64>(mem.addr(r.v)), P384_LIMBS);
    r
}

fn n384ToBe(view N384 a, *u8 p) unsafe {
    var x = a;
    natToBe(mem.cast<u64>(mem.addr(x.v)), P384_LIMBS, p, 48);
}

fn n384Cmp(view N384 a, view N384 b) : int unsafe {
    var x = a;
    var y = b;
    natCmp(mem.cast<u64>(mem.addr(x.v)), mem.cast<u64>(mem.addr(y.v)), P384_LIMBS)
}

fn n384IsZero(view N384 a) : bool {
    for i in 0..P384_LIMBS {
        if a.v[i] != 0 { return false; }
    }
    true
}

fn mod384(str hexM) : Mod384 unsafe {
    let m = n384Hex(hexM);
    var u64 x = 1;
    for i in 0..5 { x = (x * (2 - m.v[0] * x)) & 0xffffffff; }
    let m0inv = (0 - x) & 0xffffffff;
    // R^2 mod m by doubling 1 768 times
    var r = n384Small(1);
    var mm = m;
    let rp = mem.cast<u64>(mem.addr(r.v));
    let mp = mem.cast<u64>(mem.addr(mm.v));
    for i in 0..768 {
        var u64 c = 0;
        for j in 0..P384_LIMBS {
            let v = (rp[j] << 1) | c;
            rp[j] = v & 0xffffffff;
            c = v >> 32;
        }
        if c != 0 || natCmp(rp, mp, P384_LIMBS) >= 0 { natSub(rp, mp, P384_LIMBS); }
    }
    Mod384 { m: m, m0inv: m0inv, r2: r }
}

fn p384Field() : Mod384 { mod384("fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000ffffffff") }
fn p384Order() : Mod384 { mod384("ffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973") }
fn p384B() : N384 { n384Hex("b3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875ac656398d8a2ed19d2a85c8edd3ec2aef") }
fn p384Gx() : N384 { n384Hex("aa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7") }
fn p384Gy() : N384 { n384Hex("3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f") }

fn m384Mul(view Mod384 md, view N384 a, view N384 b) : N384 unsafe {
    var x = a;
    var y = b;
    var m = md.m;
    var r = n384Zero();
    var [14]u64 t;
    natMontMul(mem.cast<u64>(mem.addr(x.v)), mem.cast<u64>(mem.addr(y.v)), mem.cast<u64>(mem.addr(m.v)), md.m0inv, P384_LIMBS, mem.cast<u64>(mem.addr(t)), mem.cast<u64>(mem.addr(r.v)));
    r
}

fn m384Add(view Mod384 md, view N384 a, view N384 b) : N384 unsafe {
    var r = n384Zero();
    var u64 c = 0;
    for j in 0..P384_LIMBS {
        let v = a.v[j] + b.v[j] + c;
        r.v[j] = v & 0xffffffff;
        c = v >> 32;
    }
    var m = md.m;
    if c != 0 || n384Cmp(r, m) >= 0 { natSub(mem.cast<u64>(mem.addr(r.v)), mem.cast<u64>(mem.addr(m.v)), P384_LIMBS); }
    r
}

fn m384Sub(view Mod384 md, view N384 a, view N384 b) : N384 {
    var r = n384Zero();
    var u64 borrow = 0;
    for j in 0..P384_LIMBS {
        let d = a.v[j] - b.v[j] - borrow;
        r.v[j] = d & 0xffffffff;
        borrow = d >> 63;
    }
    if borrow != 0 {
        var u64 c = 0;
        for j in 0..P384_LIMBS {
            let v = r.v[j] + md.m.v[j] + c;
            r.v[j] = v & 0xffffffff;
            c = v >> 32;
        }
    }
    r
}

fn m384ToMont(view Mod384 md, view N384 a) : N384 { m384Mul(md, a, md.r2) }
fn m384FromMont(view Mod384 md, view N384 a) : N384 { m384Mul(md, a, n384Small(1)) }

// m384Pow is a^e for a in Montgomery form (and the result too).
fn m384Pow(view Mod384 md, view N384 a, view N384 e) : N384 {
    var r = m384ToMont(md, n384Small(1));
    var i = 383;
    while i >= 0 {
        r = m384Mul(md, r, r);
        if ((e.v[i / 32] >> u64(i % 32)) & 1) == 1 { r = m384Mul(md, r, a); }
        i -= 1;
    }
    r
}

// m384Inv is 1/a (Montgomery form in and out), by Fermat.
fn m384Inv(view Mod384 md, view N384 a) : N384 { m384Pow(md, a, m384Sub(md, md.m, n384Small(2))) }

// P384Jac is a point in Jacobian coordinates, Montgomery form; z = 0 is
// the identity.
struct P384Jac {
    N384 x;
    N384 y;
    N384 z;
}

fn p384Dbl(view Mod384 f, view P384Jac p) : P384Jac {
    if n384IsZero(p.z) || n384IsZero(p.y) { return P384Jac { x: n384Zero(), y: n384Zero(), z: n384Zero() }; }
    // dbl-2001-b, a = -3
    let delta = m384Mul(f, p.z, p.z);
    let gamma = m384Mul(f, p.y, p.y);
    let beta = m384Mul(f, p.x, gamma);
    let t = m384Mul(f, m384Sub(f, p.x, delta), m384Add(f, p.x, delta));
    let alpha = m384Add(f, m384Add(f, t, t), t);
    let beta4 = m384Add(f, m384Add(f, beta, beta), m384Add(f, beta, beta));
    let x3 = m384Sub(f, m384Mul(f, alpha, alpha), m384Add(f, beta4, beta4));
    let yz = m384Add(f, p.y, p.z);
    let z3 = m384Sub(f, m384Sub(f, m384Mul(f, yz, yz), gamma), delta);
    let g2 = m384Mul(f, gamma, gamma);
    let g4 = m384Add(f, g2, g2);
    let g8 = m384Add(f, g4, g4);
    let y3 = m384Sub(f, m384Mul(f, alpha, m384Sub(f, beta4, x3)), m384Add(f, g8, g8));
    P384Jac { x: x3, y: y3, z: z3 }
}

fn p384AddJ(view Mod384 f, view P384Jac p, view P384Jac q) : P384Jac {
    if n384IsZero(p.z) { return q; }
    if n384IsZero(q.z) { return p; }
    // add-2007-bl
    let z1z1 = m384Mul(f, p.z, p.z);
    let z2z2 = m384Mul(f, q.z, q.z);
    let u1 = m384Mul(f, p.x, z2z2);
    let u2 = m384Mul(f, q.x, z1z1);
    let s1 = m384Mul(f, m384Mul(f, p.y, q.z), z2z2);
    let s2 = m384Mul(f, m384Mul(f, q.y, p.z), z1z1);
    let h = m384Sub(f, u2, u1);
    let rr = m384Sub(f, s2, s1);
    if n384IsZero(h) {
        if n384IsZero(rr) { return p384Dbl(f, p); }
        return P384Jac { x: n384Zero(), y: n384Zero(), z: n384Zero() };
    }
    let h2 = m384Add(f, h, h);
    let i = m384Mul(f, h2, h2);
    let j = m384Mul(f, h, i);
    let r = m384Add(f, rr, rr);
    let v = m384Mul(f, u1, i);
    let x3 = m384Sub(f, m384Sub(f, m384Mul(f, r, r), j), m384Add(f, v, v));
    let s1j = m384Mul(f, s1, j);
    let y3 = m384Sub(f, m384Mul(f, r, m384Sub(f, v, x3)), m384Add(f, s1j, s1j));
    let zz = m384Add(f, p.z, q.z);
    let z3 = m384Mul(f, m384Sub(f, m384Sub(f, m384Mul(f, zz, zz), z1z1), z2z2), h);
    P384Jac { x: x3, y: y3, z: z3 }
}

// p384OnCurve checks y^2 = x^3 - 3x + b for plain x and y below p.
fn p384OnCurve(view Mod384 f, view N384 x, view N384 y) : bool {
    let xm = m384ToMont(f, x);
    let ym = m384ToMont(f, y);
    n384Cmp(m384Mul(f, ym, ym), p384Rhs(f, xm)) == 0
}

// p384Rhs is x^3 - 3x + b, Montgomery form in and out.
fn p384Rhs(view Mod384 f, view N384 xm) : N384 {
    let x3 = m384Mul(f, m384Mul(f, xm, xm), xm);
    let tx = m384Add(f, m384Add(f, xm, xm), xm);
    m384Add(f, m384Sub(f, x3, tx), m384ToMont(f, p384B()))
}

// P384PublicKey is a point on P-384 other than the identity.
struct P384PublicKey {
    priv N384 x;    // affine, plain
    priv N384 y;

    // decode reads a SEC1 point: 0x04, x, y (97 bytes) or 0x02/0x03 and x
    // (49 bytes, compressed). The point must be on the curve.
    fn decode(view List<u8> data) : P384PublicKey ! CryptoError unsafe {
        let f = p384Field();
        let p = dataOf(data);
        if data.len == 97 && p[0] == 4 {
            let x = n384FromBe(mem.offset(p, 1), 48);
            let y = n384FromBe(mem.offset(p, 49), 48);
            if n384Cmp(x, f.m) >= 0 || n384Cmp(y, f.m) >= 0 || !p384OnCurve(f, x, y) {
                return CryptoError.Encoding("p384: the point is not on the curve");
            }
            return P384PublicKey { x: x, y: y };
        }
        if data.len == 49 && (p[0] == 2 || p[0] == 3) {
            let x = n384FromBe(mem.offset(p, 1), 48);
            if n384Cmp(x, f.m) >= 0 { return CryptoError.Encoding("p384: x is not below p"); }
            let rhs = p384Rhs(f, m384ToMont(f, x));
            // p = 3 mod 4: the square root is rhs^((p + 1) / 4)
            // (p + 1) / 4 = (p - 3) / 4 + 1: shift p right by two and add one
            var e = n384Zero();
            let q = f.m;
            for j in 0..P384_LIMBS {
                let next = j + 1 < P384_LIMBS ? q.v[j + 1] : 0;
                e.v[j] = ((q.v[j] >> 2) | (next << 30)) & 0xffffffff;
            }
            e = m384Add(f, e, n384Small(1));
            let ym = m384Pow(f, rhs, e);
            if n384Cmp(m384Mul(f, ym, ym), rhs) != 0 { return CryptoError.Encoding("p384: x is not on the curve"); }
            var y = m384FromMont(f, ym);
            if (y.v[0] & 1) != u64(p[0] & 1) { y = m384Sub(f, n384Zero(), y); }
            return P384PublicKey { x: x, y: y };
        }
        CryptoError.Encoding("p384: a SEC1 point is 49 or 97 bytes starting 02, 03 or 04, not {data.len} bytes")
    }

    // encode is the uncompressed SEC1 form: 0x04, x, y (97 bytes).
    fn encode(view self) : List<u8> unsafe {
        let out = mem.alloc<u8>(97);
        out[0] = 4;
        n384ToBe(self.x, mem.offset(out, 1));
        n384ToBe(self.y, mem.offset(out, 49));
        List<u8>.fromRaw(out, 97, 97)
    }

    // verify reports whether sig (r and s, 48 bytes each, big-endian) is
    // this key's ECDSA signature of message hashed with h (SHA-384 is the
    // curve's usual hash).
    fn verify(view self, Hash h, view List<u8> message, view List<u8> sig) : bool { self.verifyDigest(hash(h, message), sig) }

    // verifyDer is verify for a DER ECDSA-Sig-Value signature, as X.509
    // and TLS carry it.
    fn verifyDer(view self, Hash h, view List<u8> message, view List<u8> sig) : bool {
        match ecdsaDerRaw(sig, 48) {
            Ok(raw) => self.verifyDigest(hash(h, message), raw),
            Err(e) => false,
        }
    }

    // verifyDigest checks r || s against a digest computed by the caller
    // (its leftmost 384 bits are used).
    fn verifyDigest(view self, view List<u8> digest, view List<u8> sig) : bool unsafe {
        if sig.len != 96 { return false; }
        let f = p384Field();
        let nm = p384Order();
        let r = n384FromBe(dataOf(sig), 48);
        let s = n384FromBe(mem.offset(dataOf(sig), 48), 48);
        if n384IsZero(r) || n384IsZero(s) || n384Cmp(r, nm.m) >= 0 || n384Cmp(s, nm.m) >= 0 { return false; }
        var e = n384FromBe(dataOf(digest), min(digest.len, 48));
        if n384Cmp(e, nm.m) >= 0 { e = m384Sub(nm, e, nm.m); }
        let w = m384Inv(nm, m384ToMont(nm, s));         // 1/s, Montgomery form
        let u1 = m384Mul(nm, e, w);                      // plain e / s
        let u2 = m384Mul(nm, r, w);                      // plain r / s
        let one = m384ToMont(f, n384Small(1));
        let g = P384Jac { x: m384ToMont(f, p384Gx()), y: m384ToMont(f, p384Gy()), z: one };
        let q = P384Jac { x: m384ToMont(f, self.x), y: m384ToMont(f, self.y), z: one };
        let gq = p384AddJ(f, g, q);
        var acc = P384Jac { x: n384Zero(), y: n384Zero(), z: n384Zero() };
        var i = 383;
        while i >= 0 {
            acc = p384Dbl(f, acc);
            let b1 = (u1.v[i / 32] >> u64(i % 32)) & 1;
            let b2 = (u2.v[i / 32] >> u64(i % 32)) & 1;
            if b1 == 1 && b2 == 1 {
                acc = p384AddJ(f, acc, gq);
            } else if b1 == 1 {
                acc = p384AddJ(f, acc, g);
            } else if b2 == 1 {
                acc = p384AddJ(f, acc, q);
            }
            i -= 1;
        }
        if n384IsZero(acc.z) { return false; }
        let zi = m384Inv(f, acc.z);
        var x = m384FromMont(f, m384Mul(f, acc.x, m384Mul(f, zi, zi)));
        if n384Cmp(x, nm.m) >= 0 { x = m384Sub(nm, x, nm.m); }
        n384Cmp(x, r) == 0
    }
}

// ecdsaDerRaw converts a DER ECDSA-Sig-Value to r || s, each size bytes.
fn ecdsaDerRaw(view List<u8> data, int size) : List<u8> ! der.DerError {
    var top = der.Reader.new(data);
    var r = ref top.readSequence()?;
    top.finish()?;
    let at = r.offset();
    let a = ref r.readUnsigned()?;
    let b = ref r.readUnsigned()?;
    r.finish()?;
    if a.len() > size || b.len() > size { return der.DerError.Malformed(at, "an ECDSA signature integer over {size} bytes"); }
    var out = List<u8>();
    for i in 0..size - a.len() { ref out.push(0); }
    ref out.append(a);
    for i in 0..size - b.len() { ref out.push(0); }
    ref out.append(b);
    out
}
