// The AES and carry-less multiply intrinsics (core.simdAesEnc,
// simdAesEncLast, simdClmulLo, simdClmulHi: aesenc, aesenclast and
// pclmulqdq on x86-64; scalarized on arm64 and in the interpreter) against
// FIPS 197's round and a bit-by-bit carry-less product, on pseudo-random
// states and keys, and FIPS 197 appendix C.1's AES-128 rounds. They run
// where the CPU has the instructions or the compiler computes them
// (crypto.useAesInstructions, or no native SIMD); all print the same.
import std.crypto;

// gmul multiplies in AES's GF(2^8).
fn gmul(u8 a, u8 b) : u8 {
    var u8 x = a;
    var u8 y = b;
    var u8 r = 0;
    for i in 0..8 {
        if y & 1 == 1 { r = r ^ x; }
        let hi = x & 0x80;
        x = u8.wrap(u32(x) << 1);
        if hi != 0 { x = x ^ 0x1b; }
        y = y >> 1;
    }
    r
}

// sbox is FIPS 197's S-box: the inverse, then the affine map.
fn sbox() : List<u8> {
    var List<u8> s = List<u8>();
    for i in 0..256 {
        var u8 inv = 0;
        for j in 1..256 {
            if gmul(u8(i), u8(j)) == 1 { inv = u8(j); }
        }
        var u8 r = 0x63;
        for k in 0..5 {
            let n = u32(k);
            r = r ^ u8.wrap((u32(inv) << n) | (u32(inv) >> ((8 - n) % 8)));
        }
        ref s.push(r);
    }
    s
}

// round is one AES round of st under key k (byte 4c + r is row r of column
// c): SubBytes, ShiftRows, MixColumns unless last, AddRoundKey.
fn round(view List<u8> sb, view List<u8> st, view List<u8> k, bool last) : List<u8> {
    var List<u8> t = List<u8>();
    for j in 0..16 {
        // row r of column c from column c + r
        let r = j % 4;
        let c = (j / 4 + r) % 4;
        ref t.push(sb[int(st[c * 4 + r])]);
    }
    var List<u8> o = t.clone();
    if !last {
        for c in 0..4 {
            let a0 = t[4 * c];
            let a1 = t[4 * c + 1];
            let a2 = t[4 * c + 2];
            let a3 = t[4 * c + 3];
            o[4 * c] = gmul(a0, 2) ^ gmul(a1, 3) ^ a2 ^ a3;
            o[4 * c + 1] = a0 ^ gmul(a1, 2) ^ gmul(a2, 3) ^ a3;
            o[4 * c + 2] = a0 ^ a1 ^ gmul(a2, 2) ^ gmul(a3, 3);
            o[4 * c + 3] = gmul(a0, 3) ^ a1 ^ a2 ^ gmul(a3, 2);
        }
    }
    for j in 0..16 { o[j] = o[j] ^ k[j]; }
    o
}

// clmul is the 128-bit carry-less product of x and y as (low, high).
fn clmul(u64 x, u64 y) : (u64, u64) {
    var u64 lo = 0;
    var u64 hi = 0;
    for i in 0..64 {
        if (y >> u64(i)) & 1 == 1 {
            lo = lo ^ (x << u64(i));
            if i > 0 { hi = hi ^ (x >> u64(64 - i)); }
        }
    }
    (lo, hi)
}

fn vec(view List<u8> b) : u32x4 {
    var [4]u32 w;
    for i in 0..4 { w[i] = u32(b[4 * i]) | (u32(b[4 * i + 1]) << 8) | (u32(b[4 * i + 2]) << 16) | (u32(b[4 * i + 3]) << 24); }
    u32x4.new(w[0], w[1], w[2], w[3])
}

fn bytes(u32x4 v) : List<u8> {
    var List<u8> o = List<u8>();
    for w in [v.x, v.y, v.z, v.w] {
        for k in 0..4 { ref o.push(u8.wrap(w >> u32(8 * k))); }
    }
    o
}

fn next(ref u64 s) : u64 {
    s = s ^ (s << 13);
    s = s ^ (s >> 7);
    s = s ^ (s << 17);
    s
}

fn main() {
    let sb = sbox();
    let on = !core.simdNative() || crypto.useAesInstructions(true);
    var bad = 0;
    var u64 seed = 0x9e3779b97f4a7c15;
    if on {
        for i in 0..300 {
            var List<u8> st = List<u8>();
            var List<u8> k = List<u8>();
            for j in 0..16 {
                ref st.push(u8.wrap(next(ref seed)));
                ref k.push(u8.wrap(next(ref seed)));
            }
            let e = bytes(core.simdAesEnc(vec(st), vec(k)));
            let l = bytes(core.simdAesEncLast(vec(st), vec(k)));
            if e != round(sb, st, k, false) { bad += 1; }
            if l != round(sb, st, k, true) { bad += 1; }
            let a = u64x2.new(next(ref seed), next(ref seed));
            let b = u64x2.new(next(ref seed), next(ref seed));
            let pl = core.simdClmulLo(a, b);
            let ph = core.simdClmulHi(a, b);
            let (l0, h0) = clmul(a.get(0), b.get(0));
            let (l1, h1) = clmul(a.get(1), b.get(1));
            if pl.get(0) != l0 || pl.get(1) != h0 || ph.get(0) != l1 || ph.get(1) != h1 { bad += 1; }
        }
    }
    print("aesenc, aesenclast, clmul mismatches: {bad}");

    // FIPS 197 C.1: AES-128 of 00112233..ff under 00010203..0f, rounds
    // from the expanded key's round keys (computed here)
    var List<u8> w = List<u8>();
    for i in 0..16 { ref w.push(u8(i)); }
    var u8 rcon = 1;
    for i in 4..44 {
        var List<u8> t = w.asSlice().sub(4 * i - 4, 4 * i).toList();
        if i % 4 == 0 {
            t = [sb[int(t[1])] ^ rcon, sb[int(t[2])], sb[int(t[3])], sb[int(t[0])]];
            rcon = gmul(rcon, 2);
        }
        for j in 0..4 { ref w.push(w[4 * i - 16 + j] ^ t[j]); }
    }
    var List<u8> pt = List<u8>();
    for i in 0..16 { ref pt.push(u8.wrap(i * 17)); }
    var out = "";
    if on {
        var s = core.simdXor(vec(pt), vec(w.asSlice().sub(0, 16).toList()));
        for r in 1..10 { s = core.simdAesEnc(s, vec(w.asSlice().sub(16 * r, 16 * r + 16).toList())); }
        s = core.simdAesEncLast(s, vec(w.asSlice().sub(160, 176).toList()));
        out = "{bytes(s):hex}";
    } else {
        var s = pt.clone();
        for j in 0..16 { s[j] = s[j] ^ w[j]; }
        for r in 1..11 { s = round(sb, s, w.asSlice().sub(16 * r, 16 * r + 16).toList(), r == 10); }
        out = "{s:hex}";
    }
    print("fips 197 c.1 {out}");
}
