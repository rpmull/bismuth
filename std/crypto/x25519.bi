// X25519 (RFC 7748): Diffie-Hellman on Curve25519 with the Montgomery
// ladder, in constant time.
//
//   let mine = crypto.X25519Key.generate()?;
//   send(mine.publicKey());                              // 32 bytes
//   let shared = mine.sharedSecret(theirPublicKey)?;     // 32 bytes; hash it before use

// feInvert is 1/z (z^(p-2)); 0 for 0.
fn feInvert(view Fe z) : Fe {
    var t0 = feSq(z);
    var t1 = feSq(feSq(t0));
    t1 = feMul(z, t1);
    t0 = feMul(t0, t1);
    var t2 = feSq(t0);
    t1 = feMul(t1, t2);              // z^(2^5 - 1)
    t2 = feSqN(t1, 5);
    t1 = feMul(t2, t1);              // 2^10 - 1
    t2 = feSqN(t1, 10);
    t2 = feMul(t2, t1);              // 2^20 - 1
    var t3 = feSqN(t2, 20);
    t2 = feMul(t3, t2);              // 2^40 - 1
    t2 = feSqN(t2, 10);
    t1 = feMul(t2, t1);              // 2^50 - 1
    t2 = feSqN(t1, 50);
    t2 = feMul(t2, t1);              // 2^100 - 1
    t3 = feSqN(t2, 100);
    t2 = feMul(t3, t2);              // 2^200 - 1
    t2 = feSqN(t2, 50);
    t1 = feMul(t2, t1);              // 2^250 - 1
    t1 = feSqN(t1, 5);               // 2^255 - 2^5
    feMul(t1, t0)                    // 2^255 - 21
}

// fePow22523 is z^((p - 5) / 8) = z^(2^252 - 3), the core of a square
// root.
fn fePow22523(view Fe z) : Fe {
    var t0 = feSq(z);
    var t1 = feSq(feSq(t0));
    t1 = feMul(z, t1);
    t0 = feMul(t0, t1);
    t0 = feSq(t0);
    t0 = feMul(t1, t0);              // 2^5 - 1
    t1 = feSqN(t0, 5);
    t0 = feMul(t1, t0);              // 2^10 - 1
    t1 = feSqN(t0, 10);
    t1 = feMul(t1, t0);              // 2^20 - 1
    var t2 = feSqN(t1, 20);
    t1 = feMul(t2, t1);              // 2^40 - 1
    t1 = feSqN(t1, 10);
    t0 = feMul(t1, t0);              // 2^50 - 1
    t1 = feSqN(t0, 50);
    t1 = feMul(t1, t0);              // 2^100 - 1
    t2 = feSqN(t1, 100);
    t1 = feMul(t2, t1);              // 2^200 - 1
    t1 = feSqN(t1, 50);
    t0 = feMul(t1, t0);              // 2^250 - 1
    t0 = feSqN(t0, 2);               // 2^252 - 4
    feMul(t0, z)
}

// feSqN squares f n times.
fn feSqN(view Fe f, int n) : Fe {
    var r = feSq(f);
    for i in 1..n { r = feSq(r); }
    r
}

// feIsZero is 1 when f is 0 mod p and 0 otherwise.
fn feIsZero(view Fe f) : i64 unsafe {
    var [32]u8 s;
    let sp = mem.cast<u8>(mem.addr(s));
    feToBytes(f, sp);
    let x = le64(sp, 0) | le64(sp, 8) | le64(sp, 16) | le64(sp, 24);
    i64.wrap(ctIsZero64(x))
}

// feIsNegative is the low bit of f's canonical encoding, its "sign".
fn feIsNegative(view Fe f) : i64 unsafe {
    var [32]u8 s;
    let sp = mem.cast<u8>(mem.addr(s));
    feToBytes(f, sp);
    i64(s[0] & 1)
}

// x25519Raw writes scalar * u to out: the 32-byte scalar at k (clamped
// here) and the u-coordinate at u (its top bit ignored), all 32 bytes.
fn x25519Raw(*u8 k, *u8 u, *u8 out) unsafe {
    var [32]u8 e;
    let ep = mem.cast<u8>(mem.addr(e));
    core.memcpy(ep, k, 32);
    e[0] = e[0] & 248;
    e[31] = (e[31] & 127) | 64;
    let x1 = feFromBytes(u);
    var x2 = feOne();
    var z2 = feZero();
    var x3 = x1;
    var z3 = feOne();
    var i64 swap = 0;
    var t = 254;
    while t >= 0 {
        let bit = i64((e[t >> 3] >> u8.wrap(t & 7)) & 1);
        swap = swap ^ bit;
        feCswap(ref x2, ref x3, swap);
        feCswap(ref z2, ref z3, swap);
        swap = bit;
        let a = feAdd(x2, z2);
        let aa = feSq(a);
        let b = feSub(x2, z2);
        let bb = feSq(b);
        let ee = feSub(aa, bb);
        let c = feAdd(x3, z3);
        let d = feSub(x3, z3);
        let da = feMul(d, a);
        let cb = feMul(c, b);
        x3 = feSq(feAdd(da, cb));
        z3 = feMul(x1, feSq(feSub(da, cb)));
        x2 = feMul(aa, bb);
        z2 = feMul(ee, feAdd(aa, feMulSmall(ee, 121665)));
        t -= 1;
    }
    feCswap(ref x2, ref x3, swap);
    feCswap(ref z2, ref z3, swap);
    feToBytes(feMul(x2, feInvert(z2)), out);
    wipe(ep, 32);
}

// x25519 is the X25519 function: a 32-byte scalar times a 32-byte
// u-coordinate. It fails with CryptoError.Invalid when the result is all
// zeros, which a peer's small-order point produces; RFC 7748 asks
// protocols to reject that.
fn x25519(view List<u8> scalar, view List<u8> point) : List<u8> ! CryptoError unsafe {
    if scalar.len != 32 { return CryptoError.Invalid("x25519: scalar is {scalar.len} bytes, not 32"); }
    if point.len != 32 { return CryptoError.Invalid("x25519: point is {point.len} bytes, not 32"); }
    var [32]u8 out;
    let op = mem.cast<u8>(mem.addr(out));
    x25519Raw(dataOf(scalar), dataOf(point), op);
    if ctIsZero64(le64(op, 0) | le64(op, 8) | le64(op, 16) | le64(op, 24)) == 1 {
        return CryptoError.Invalid("x25519: the shared secret is zero (a small-order point)");
    }
    bytesOf(op, 32)
}

// x25519Base is scalar times the base point 9: the public key of a
// 32-byte private key.
fn x25519Base(view List<u8> scalar) : List<u8> ! CryptoError {
    var nine = List<u8>();
    ref nine.push(9);
    for i in 1..32 { ref nine.push(0); }
    x25519(scalar, nine)
}

// X25519Key is a private key for X25519 key agreement.
struct X25519Key {
    priv [32]u8 key;
    priv [32]u8 pub;

    // fromBytes takes a 32-byte private key (any 32 bytes; X25519 clamps
    // them).
    fn fromBytes(view List<u8> key) : X25519Key ! CryptoError unsafe {
        if key.len != 32 { return CryptoError.Invalid("x25519: private key is {key.len} bytes, not 32"); }
        var [32]u8 k;
        var [32]u8 p;
        core.memcpy(mem.cast<u8>(mem.addr(k)), dataOf(key), 32);
        var [32]u8 nine;
        nine[0] = 9;
        x25519Raw(mem.cast<u8>(mem.addr(k)), mem.cast<u8>(mem.addr(nine)), mem.cast<u8>(mem.addr(p)));
        X25519Key { key: k, pub: p }
    }

    // generate makes a new key from the OS's secure random generator.
    fn generate() : X25519Key ! CryptoError { X25519Key.fromBytes(randomBytes(32)?) }

    // bytes is the 32-byte private key.
    fn bytes(view self) : List<u8> unsafe { bytesOf(mem.cast<u8>(mem.addr(self.key)), 32) }

    // publicKey is the 32-byte public key to send to the peer.
    fn publicKey(view self) : List<u8> unsafe { bytesOf(mem.cast<u8>(mem.addr(self.pub)), 32) }

    // sharedSecret is X25519 of this key and the peer's public key; see
    // x25519 for the all-zero check.
    fn sharedSecret(view self, view List<u8> peer) : List<u8> ! CryptoError unsafe {
        x25519(bytesOf(mem.cast<u8>(mem.addr(self.key)), 32), peer)
    }
}
