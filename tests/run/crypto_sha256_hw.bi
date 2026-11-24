// SHA-256 with the CPU's SHA instructions (x86-64's SHA extensions,
// arm64's SHA2) and without: FIPS 180-4's known answers both ways, every
// length to 300 bytes and pieces of a long message alike, and the x86-64
// instructions themselves (core.simdSha256Rnds2, Msg1, Msg2, Alignr)
// against their definitions in Intel's SDM on pseudo-random operands.
// On arm64 those are scalarized, so the check holds there too; on an
// x86-64 CPU without them it is skipped (and prints the same).

import std.crypto;
import std.os;

fn hexOf(view List<u8> b) : str { "{b:hex}" }

fn digest(crypto.Hash h, view List<u8> data) : str { hexOf(crypto.hash(h, data)) }

fn rotr(u32 x, int n) : u32 { (x >> n) | (x << (32 - n)) }
fn s0(u32 x) : u32 { rotr(x, 7) ^ rotr(x, 18) ^ (x >> 3) }
fn s1(u32 x) : u32 { rotr(x, 17) ^ rotr(x, 19) ^ (x >> 10) }
fn b0(u32 x) : u32 { rotr(x, 2) ^ rotr(x, 13) ^ rotr(x, 22) }
fn b1(u32 x) : u32 { rotr(x, 6) ^ rotr(x, 11) ^ rotr(x, 25) }

fn lanes(u32x4 v) : [4]u32 {
    var [4]u32 a;
    a[0] = v.x;
    a[1] = v.y;
    a[2] = v.z;
    a[3] = v.w;
    a
}

fn vec([4]u32 a) : u32x4 { u32x4.new(a[0], a[1], a[2], a[3]) }

// rnds2 as the SDM defines sha256rnds2 (a = (h, g, d, c), b = (f, e, b, a))
fn rnds2([4]u32 x, [4]u32 y, [4]u32 wk) : [4]u32 {
    var ra = y[3];
    var rb = y[2];
    var rc = x[3];
    var rd = x[2];
    var re = y[1];
    var rf = y[0];
    var rg = x[1];
    var rh = x[0];
    for i in 0..2 {
        let ch = (re & rf) ^ (~re & rg);
        let maj = (ra & rb) ^ (ra & rc) ^ (rb & rc);
        let t1 = ch + b1(re) + wk[i] + rh;
        let t2 = maj + b0(ra);
        rh = rg;
        rg = rf;
        rf = re;
        re = t1 + rd;
        rd = rc;
        rc = rb;
        rb = ra;
        ra = t1 + t2;
    }
    [rf, re, rb, ra]
}

fn msg1([4]u32 x, [4]u32 y) : [4]u32 { [x[0] + s0(x[1]), x[1] + s0(x[2]), x[2] + s0(x[3]), x[3] + s0(y[0])] }

fn msg2([4]u32 x, [4]u32 y) : [4]u32 {
    let w16 = x[0] + s1(y[2]);
    let w17 = x[1] + s1(y[3]);
    [w16, w17, x[2] + s1(w16), x[3] + s1(w17)]
}

// the 16 bytes of b then a from byte n on
fn alignr([4]u32 a, [4]u32 b, int n) : [4]u32 {
    var [32]u8 bs;
    for i in 0..4 {
        for j in 0..4 {
            bs[4 * i + j] = u8.wrap(b[i] >> (8 * j));
            bs[16 + 4 * i + j] = u8.wrap(a[i] >> (8 * j));
        }
    }
    var [4]u32 r;
    for i in 0..4 {
        var w = u32(0);
        for j in 0..4 { w = w | (u32(bs[n + 4 * i + j]) << (8 * j)); }
        r[i] = w;
    }
    r
}

fn same([4]u32 a, [4]u32 b) : bool { a[0] == b[0] && a[1] == b[1] && a[2] == b[2] && a[3] == b[3] }

fn instructionChecks() {
    // x86-64 without the SHA extensions: nothing to run them on
    let can = os.ARCH != "x86_64" || crypto.useShaInstructions(true);
    var bad = 0;
    var st = u64(0x9e3779b97f4a7c15);
    for round in 0..2000 {
        var [12]u32 r;
        for i in 0..12 {
            st = st ^ (st << 13);
            st = st ^ (st >> 7);
            st = st ^ (st << 17);
            r[i] = u32.wrap(st);
        }
        let x = [r[0], r[1], r[2], r[3]];
        let y = [r[4], r[5], r[6], r[7]];
        let z = [r[8], r[9], r[10], r[11]];
        if !can { continue; }
        if !same(lanes(core.simdSha256Rnds2(vec(x), vec(y), vec(z))), rnds2(x, y, z)) { bad += 1; }
        if !same(lanes(core.simdSha256Msg1(vec(x), vec(y))), msg1(x, y)) { bad += 1; }
        if !same(lanes(core.simdSha256Msg2(vec(x), vec(y))), msg2(x, y)) { bad += 1; }
        if !same(lanes(core.simdAlignr(vec(x), vec(y), 4)), alignr(x, y, 4)) { bad += 1; }
        if !same(lanes(core.simdAlignr(vec(x), vec(y), 8)), alignr(x, y, 8)) { bad += 1; }
        if !same(lanes(core.simdAlignr(vec(x), vec(y), 13)), alignr(x, y, 13)) { bad += 1; }
    }
    print("instructions: {bad} wrong");
}

fn knownAnswers(str label) {
    let abc = "abc".bytes();
    let two = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".bytes();
    let four = "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu".bytes();
    var List<u8> million = List<u8>.withCapacity(1000000);
    for i in 0..1000000 { ref million.push(97); }
    let empty = List<u8>();
    var ok = digest(crypto.Hash.Sha256, empty) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
    ok = ok && digest(crypto.Hash.Sha256, abc) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
    ok = ok && digest(crypto.Hash.Sha256, two) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1";
    ok = ok && digest(crypto.Hash.Sha256, four) == "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1";
    ok = ok && digest(crypto.Hash.Sha256, million) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0";
    ok = ok && digest(crypto.Hash.Sha224, abc) == "23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7";
    ok = ok && digest(crypto.Hash.Sha224, two) == "75388b16512776cc5dba5da1fd890150b0c6455cb4f58b1952522525";
    ok = ok && hexOf(crypto.hmac(crypto.Hash.Sha256, "key".bytes(), "The quick brown fox jumps over the lazy dog".bytes())) == "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8";
    print("{label}: known answers {ok}");
}

fn main() {
    let hw = crypto.useShaInstructions(true);
    knownAnswers("instructions where the CPU has them");
    var List<u8> data = List<u8>.withCapacity(5000);
    var x = u32(12345);
    for i in 0..5000 {
        x = x * 1103515245 + 12345;
        ref data.push(u8.wrap(x >> 16));
    }
    var List<str> fast = [];
    for n in 0..=300 { ref fast.push(digest(crypto.Hash.Sha256, data.asSlice().sub(0, n).toList())); }
    var h = crypto.Hasher.new(crypto.Hash.Sha256);
    var at = 0;
    var step = 1;
    while at < data.len() {
        let end = min(at + step, data.len());
        ref h.update(data.asSlice().sub(at, end).toList());
        at = end;
        step = step * 3 % 211 + 1;
    }
    let piecesFast = hexOf(h.finish());

    crypto.useShaInstructions(false);
    knownAnswers("scalar");
    var diff = 0;
    for n in 0..=300 {
        if digest(crypto.Hash.Sha256, data.asSlice().sub(0, n).toList()) != fast[n] { diff += 1; }
    }
    print("lengths 0..300: {diff} differ");
    print("pieces same: {piecesFast == digest(crypto.Hash.Sha256, data)}");
    crypto.useShaInstructions(hw);
    instructionChecks();
}
