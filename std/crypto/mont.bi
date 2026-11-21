// Arithmetic modulo a 256-bit odd modulus in Montgomery form (R = 2^256),
// for the P-256 field and group order and Ed25519's group order. A value
// is eight 32-bit limbs, least significant first, each held in a u64 so
// that a limb product plus two limbs fits without a 128-bit multiply.
// Every operation runs in time independent of the values.

struct U256 {
    [8]u64 v;
}

// Modulus is m with -1/m mod 2^32 and R^2 mod m.
struct Modulus {
    U256 m;
    u64 m0inv;
    U256 r2;
}

fn u256Zero() : U256 {
    var [8]u64 v;
    U256 { v: v }
}

// u256Small is the value x (below 2^32).
fn u256Small(u64 x) : U256 {
    var r = u256Zero();
    r.v[0] = x;
    r
}

// u256Of builds a value from its eight 32-bit limbs, least significant
// first.
fn u256Of(u64 a0, u64 a1, u64 a2, u64 a3, u64 a4, u64 a5, u64 a6, u64 a7) : U256 {
    var r = u256Zero();
    r.v[0] = a0;
    r.v[1] = a1;
    r.v[2] = a2;
    r.v[3] = a3;
    r.v[4] = a4;
    r.v[5] = a5;
    r.v[6] = a6;
    r.v[7] = a7;
    r
}

// u256FromBe reads 32 big-endian bytes at p (not reduced).
fn u256FromBe(*u8 p) : U256 unsafe {
    var r = u256Zero();
    for i in 0..8 { r.v[i] = u64(be32(p, 28 - i * 4)); }
    r
}

// u256FromLe reads 32 little-endian bytes at p (not reduced).
fn u256FromLe(*u8 p) : U256 unsafe {
    var r = u256Zero();
    for i in 0..8 { r.v[i] = u64(le32(p, i * 4)); }
    r
}

fn u256ToBe(view U256 a, *u8 p) unsafe {
    for i in 0..8 { putBe32(p, 28 - i * 4, u32.wrap(a.v[i])); }
}

fn u256ToLe(view U256 a, *u8 p) unsafe {
    for i in 0..8 { putLe32(p, i * 4, u32.wrap(a.v[i])); }
}

// u256Lt is 1 when a < b and 0 otherwise.
fn u256Lt(view U256 a, view U256 b) : u64 {
    var u64 borrow = 0;
    for i in 0..8 {
        let d = a.v[i] - b.v[i] - borrow;
        borrow = d >> 63;
    }
    borrow
}

// u256IsZero is 1 when a is zero and 0 otherwise.
fn u256IsZero(view U256 a) : u64 {
    var u64 acc = 0;
    for i in 0..8 { acc = acc | a.v[i]; }
    ctIsZero64(acc)
}

// u256Eq is 1 when a == b and 0 otherwise.
fn u256Eq(view U256 a, view U256 b) : u64 {
    var u64 acc = 0;
    for i in 0..8 { acc = acc | (a.v[i] ^ b.v[i]); }
    ctIsZero64(acc)
}

// u256Select is b when bit is 1 and a when it is 0.
fn u256Select(view U256 a, view U256 b, u64 bit) : U256 {
    let m = 0 - bit;
    var r = u256Zero();
    for i in 0..8 { r.v[i] = a.v[i] ^ ((a.v[i] ^ b.v[i]) & m); }
    r
}

// u256Bit is bit i of a.
fn u256Bit(view U256 a, int i) : u64 { (a.v[i >> 5] >> u64(i & 31)) & 1 }

// modReduceOnce is a - m when a >= m (for a below 2m with carry hi into
// bit 256), else a.
fn modReduceOnce(view U256 a, u64 hi, view U256 m) : U256 {
    var d = u256Zero();
    var u64 borrow = 0;
    for i in 0..8 {
        let x = a.v[i] - m.v[i] - borrow;
        d.v[i] = x & 0xffffffff;
        borrow = x >> 63;
    }
    // keep a - m unless it went negative with no carry to absorb it
    u256Select(a, d, hi | (borrow ^ 1))
}

// modAdd is a + b mod m, for a and b below m.
fn modAdd(view U256 a, view U256 b, view Modulus md) : U256 {
    var s = u256Zero();
    var u64 c = 0;
    for i in 0..8 {
        let x = a.v[i] + b.v[i] + c;
        s.v[i] = x & 0xffffffff;
        c = x >> 32;
    }
    modReduceOnce(s, c, md.m)
}

// modSub is a - b mod m, for a and b below m.
fn modSub(view U256 a, view U256 b, view Modulus md) : U256 {
    var d = u256Zero();
    var u64 borrow = 0;
    for i in 0..8 {
        let x = a.v[i] - b.v[i] - borrow;
        d.v[i] = x & 0xffffffff;
        borrow = x >> 63;
    }
    // add m back when it went negative
    let mask = 0 - borrow;
    var r = u256Zero();
    var u64 c = 0;
    for i in 0..8 {
        let x = d.v[i] + (md.m.v[i] & mask) + c;
        r.v[i] = x & 0xffffffff;
        c = x >> 32;
    }
    r
}

// modNeg is -a mod m, for a below m.
fn modNeg(view U256 a, view Modulus md) : U256 { modSub(u256Zero(), a, md) }

// montMul is a * b / R mod m, for a below R and b below m (CIOS).
fn montMul(view U256 a, view U256 b, view Modulus md) : U256 unsafe {
    var [10]u64 tt;
    let t = mem.cast<u64>(mem.addr(tt));
    for i in 0..10 { t[i] = 0; }
    let ap = mem.cast<u64>(mem.addr(a.v));
    let bp = mem.cast<u64>(mem.addr(b.v));
    let mp = mem.cast<u64>(mem.addr(md.m.v));
    let m0inv = md.m0inv;
    for i in 0..8 {
        let bi = bp[i];
        var u64 c = 0;
        for j in 0..8 {
            let x = t[j] + ap[j] * bi + c;
            t[j] = x & 0xffffffff;
            c = x >> 32;
        }
        var x = t[8] + c;
        t[8] = x & 0xffffffff;
        t[9] = x >> 32;
        let q = (t[0] * m0inv) & 0xffffffff;
        x = t[0] + q * mp[0];
        c = x >> 32;
        for j in 1..8 {
            x = t[j] + q * mp[j] + c;
            t[j - 1] = x & 0xffffffff;
            c = x >> 32;
        }
        x = t[8] + c;
        t[7] = x & 0xffffffff;
        t[8] = t[9] + (x >> 32);
    }
    var r = u256Zero();
    for i in 0..8 { r.v[i] = t[i]; }
    modReduceOnce(r, t[8], md.m)
}

fn montSq(view U256 a, view Modulus md) : U256 { montMul(a, a, md) }

// toMont is a * R mod m, for a below R.
fn toMont(view U256 a, view Modulus md) : U256 { montMul(a, md.r2, md) }

// fromMont is a / R mod m: a value back from Montgomery form.
fn fromMont(view U256 a, view Modulus md) : U256 { montMul(a, u256Small(1), md) }

// montPow is a^e in Montgomery form (a in Montgomery form), for a public
// exponent e: square and multiply, the same steps for any a.
fn montPow(view U256 a, view U256 e, view Modulus md) : U256 {
    var r = toMont(u256Small(1), md);
    var i = 255;
    while i >= 0 {
        r = montSq(r, md);
        if u256Bit(e, i) == 1 { r = montMul(r, a, md); }
        i -= 1;
    }
    r
}

// modReduce512 is the 512-bit value lo + hi * 2^256 mod m, as a plain
// (not Montgomery) value; r3 is R^3 mod m.
fn modReduce512(view U256 lo, view U256 hi, view Modulus md, view U256 r3) : U256 {
    let a = montMul(hi, r3, md);     // hi * R^2: Montgomery form of hi * R
    let b = montMul(lo, md.r2, md);  // lo * R: Montgomery form of lo
    fromMont(modAdd(a, b, md), md)
}
