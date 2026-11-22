// Arithmetic modulo a 256-bit odd modulus in Montgomery form (R = 2^260),
// for the P-256 field and group order and Ed25519's group order. A value
// is five 52-bit limbs, least significant first, each in a u64. Products
// are 128 bits wide (core.mulHi gives the high half), and 52-bit limbs
// leave room to add them up without carry flags. Every operation runs in
// time independent of the values.

const M52 = 0xfffffffffffff;

struct U256 {
    [5]u64 v;
}

// Modulus is m with -1/m mod 2^52 and R^2 mod m.
struct Modulus {
    U256 m;
    u64 m0inv;
    U256 r2;
}

fn u256Zero() : U256 {
    var [5]u64 v;
    U256 { v: v }
}

// u256Small is the value x (below 2^52).
fn u256Small(u64 x) : U256 {
    var r = u256Zero();
    r.v[0] = x;
    r
}

// u256Words builds a value from four 64-bit words, least significant
// first.
fn u256Words(u64 w0, u64 w1, u64 w2, u64 w3) : U256 {
    var r = u256Zero();
    r.v[0] = w0 & M52;
    r.v[1] = ((w0 >> 52) | (w1 << 12)) & M52;
    r.v[2] = ((w1 >> 40) | (w2 << 24)) & M52;
    r.v[3] = ((w2 >> 28) | (w3 << 36)) & M52;
    r.v[4] = w3 >> 16;
    r
}

// u256Word is 64-bit word i (0 to 3) of a, for a below 2^256.
fn u256Word(view U256 a, int i) : u64 {
    match i {
        0 => a.v[0] | (a.v[1] << 52),
        1 => (a.v[1] >> 12) | (a.v[2] << 40),
        2 => (a.v[2] >> 24) | (a.v[3] << 28),
        _ => (a.v[3] >> 36) | (a.v[4] << 16),
    }
}

// u256Of builds a value from eight 32-bit pieces, least significant
// first.
fn u256Of(u64 a0, u64 a1, u64 a2, u64 a3, u64 a4, u64 a5, u64 a6, u64 a7) : U256 {
    u256Words(a0 | (a1 << 32), a2 | (a3 << 32), a4 | (a5 << 32), a6 | (a7 << 32))
}

// u256FromBe reads 32 big-endian bytes at p (not reduced).
fn u256FromBe(*u8 p) : U256 unsafe { u256Words(be64(p, 24), be64(p, 16), be64(p, 8), be64(p, 0)) }

// u256FromLe reads 32 little-endian bytes at p (not reduced).
fn u256FromLe(*u8 p) : U256 unsafe { u256Words(le64(p, 0), le64(p, 8), le64(p, 16), le64(p, 24)) }

fn u256ToBe(view U256 a, *u8 p) unsafe {
    for i in 0..4 { putBe64(p, 24 - i * 8, u256Word(a, i)); }
}

fn u256ToLe(view U256 a, *u8 p) unsafe {
    for i in 0..4 { putLe64(p, i * 8, u256Word(a, i)); }
}

// u256Sub is a - b mod 2^260 with the borrow out (1 when a < b).
fn u256Sub(view U256 a, view U256 b) : (U256, u64) {
    var r = u256Zero();
    var u64 w = 0;
    for i in 0..5 {
        let d = a.v[i] - b.v[i] - w;
        r.v[i] = d & M52;
        w = d >> 63;
    }
    (r, w)
}

// u256Lt is 1 when a < b and 0 otherwise.
fn u256Lt(view U256 a, view U256 b) : u64 {
    let (d, w) = u256Sub(a, b);
    w
}

// u256IsZero is 1 when a is zero and 0 otherwise.
fn u256IsZero(view U256 a) : u64 { ctIsZero64(a.v[0] | a.v[1] | a.v[2] | a.v[3] | a.v[4]) }

// u256Eq is 1 when a == b and 0 otherwise.
fn u256Eq(view U256 a, view U256 b) : u64 {
    ctIsZero64((a.v[0] ^ b.v[0]) | (a.v[1] ^ b.v[1]) | (a.v[2] ^ b.v[2]) | (a.v[3] ^ b.v[3]) | (a.v[4] ^ b.v[4]))
}

// u256Select is b when bit is 1 and a when it is 0.
fn u256Select(view U256 a, view U256 b, u64 bit) : U256 {
    let m = 0 - bit;
    var r = u256Zero();
    r.v[0] = a.v[0] ^ ((a.v[0] ^ b.v[0]) & m);
    r.v[1] = a.v[1] ^ ((a.v[1] ^ b.v[1]) & m);
    r.v[2] = a.v[2] ^ ((a.v[2] ^ b.v[2]) & m);
    r.v[3] = a.v[3] ^ ((a.v[3] ^ b.v[3]) & m);
    r.v[4] = a.v[4] ^ ((a.v[4] ^ b.v[4]) & m);
    r
}

// u256Bit is bit i of a.
fn u256Bit(view U256 a, int i) : u64 { (a.v[i / 52] >> u64(i % 52)) & 1 }

// modReduceOnce is a - m when a >= m, else a, for a below 2m.
fn modReduceOnce(view U256 a, view U256 m) : U256 {
    let (d, w) = u256Sub(a, m);
    u256Select(a, d, w ^ 1)
}

// modAdd is a + b mod m, for a and b below m.
fn modAdd(view U256 a, view U256 b, view Modulus md) : U256 {
    var s = u256Zero();
    var u64 c = 0;
    for i in 0..5 {
        let x = a.v[i] + b.v[i] + c;
        s.v[i] = x & M52;
        c = x >> 52;
    }
    modReduceOnce(s, md.m)
}

// modSub is a - b mod m, for a and b below m.
fn modSub(view U256 a, view U256 b, view Modulus md) : U256 {
    let (d, w) = u256Sub(a, b);
    // add m back when it went negative (the carry out cancels the borrow)
    let mask = 0 - w;
    var r = u256Zero();
    var u64 c = 0;
    for i in 0..5 {
        let x = d.v[i] + (md.m.v[i] & mask) + c;
        r.v[i] = x & M52;
        c = x >> 52;
    }
    r
}

// modNeg is -a mod m, for a below m.
fn modNeg(view U256 a, view Modulus md) : U256 { modSub(u256Zero(), a, md) }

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
// (not Montgomery) value; r3 is 2^256 R^2 mod m.
fn modReduce512(view U256 lo, view U256 hi, view Modulus md, view U256 r3) : U256 {
    let a = montMul(hi, r3, md);     // hi 2^256 R: Montgomery form of hi 2^256
    let b = montMul(lo, md.r2, md);  // lo * R: Montgomery form of lo
    fromMont(modAdd(a, b, md), md)
}
