// std.core's byte shuffle (pshufb: u8x16.shuffle, behind u8x16.ssse3(),
// and u8x32.shuffle), sign (psignw, psignd) and horizontal add (phaddw,
// phaddd) on edge values: table lookups with out-of-range and zeroing
// indices, a GF(256) multiply by nibble tables (as a Reed-Solomon FEC
// does) checked against the scalar one, signs of zero, negative and
// minimum lanes, wrapping sums. The 32-byte forms are checked against
// their 128-bit halves where they run (AVX2, or scalars on arm64 and in
// the interpreter), and native() and ssse3(), asked once per process,
// answer the same each time. All print the same.

fn u8s(view List<int> xs) : [16]u8 {
    var [16]u8 a;
    for i, x in xs { a[i] = u8.wrap(x); }
    a
}

// refShuffle is pshufb lane by lane, for a CPU without SSSE3.
fn refShuffle(u8x16 t, u8x16 idx) : u8x16 {
    let ta = t.toArray();
    var [16]u8 r;
    for i, x in idx.toArray() { r[i] = if x >= 128 { 0 } else { ta[int(x & 15)] }; }
    u8x16.fromArray(r)
}

fn shuf(u8x16 t, u8x16 idx) : u8x16 { if u8x16.ssse3() { t.shuffle(idx) } else { refShuffle(t, idx) } }

// gfMul multiplies in GF(256) with the polynomial 0x11d.
fn gfMul(int a, int b) : int {
    var x = a;
    var y = b;
    var r = 0;
    while y != 0 {
        if y & 1 != 0 { r = r ^ x; }
        x = x << 1;
        if x & 256 != 0 { x = x ^ 0x11d; }
        y = y >> 1;
    }
    r
}

fn gfTables(int c) : (u8x16, u8x16) {
    var [16]u8 lo;
    var [16]u8 hi;
    for n in 0..16 {
        lo[n] = u8.wrap(gfMul(c, n));
        hi[n] = u8.wrap(gfMul(c, n << 4));
    }
    (u8x16.fromArray(lo), u8x16.fromArray(hi))
}

// gfMulVec multiplies sixteen bytes by c: lo[x & 15] ^ hi[x >> 4].
fn gfMulVec(u8x16 x, u8x16 lo, u8x16 hi) : u8x16 {
    let m = u8x16.splat(15);
    let l = shuf(lo, x.and(m));
    let h = shuf(hi, x.asI16x8().shr(4).asU8x16().and(m));
    l.xor(h)
}

fn lines(int n) : List<str> {
    var List<str> out = [];
    var [16]u8 tv;
    for i in 0..16 { tv[i] = u8.wrap(10 * i + 5); }
    let t = u8x16.fromArray(tv);
    let idx = u8x16.fromArray(u8s([0, 15, 1, 14, 16, 31, 0x7f, 0x80, 0x8f, 0xff, 7, 7, 0x40, 0x23, 0x90, 9]));
    ref out.push("shuffle {t} {shuf(t, idx)} {shuf(idx, t)}");
    let x = u8x16.fromArray(u8s([0, 1, 2, 3, 0x10, 0x80, 0xff, 0x1d, 0x8e, 0x47, 0xa5, 0x5a, 0xc3, 0x3c, 0x77, 0xee]));
    var gf = true;
    for c in [2, 0x1d, 0x8e, 0xff] {
        let (lo, hi) = gfTables(c);
        let p = gfMulVec(x, lo, hi);
        ref out.push("gf {c} {p}");
        for i, b in x.toArray() {
            if int(p.get(i)) != gfMul(c, int(b)) { gf = false; }
        }
    }
    ref out.push("gf matches scalar {gf}");
    let a = i16x8.new(5, -5, 32767, -32768, 0, 1000, -1000, 7);
    let s = i16x8.new(-1, -1, -3, -1, -9, 0, 0, 32767);
    ref out.push("sign16 {a.sign(s)} {s.sign(a)} {a.sign(a)}");
    ref out.push("hadd16 {a.hadd(s)} {s.hadd(a)} {i16x8.splat(32767).hadd(i16x8.splat(-32768))}");
    let c = i32x4.new(7, -2147483648, 2147483647, i32(-n));
    let d = i32x4.new(-1, -1, 0, -2147483648);
    ref out.push("sign32 {c.sign(d)} {d.sign(c)} {c.sign(i32x4.splat(1))}");
    ref out.push("hadd32 {c.hadd(d)} {d.hadd(c)}");
    let u = u32x4.new(0xffffffff, 1, 0x80000000, 0x80000000);
    ref out.push("hadd u32 {u.hadd(u32x4.new(1, 2, 3, u32(n))):x}");
    out
}

// cat joins the printed halves "(a, b)" and "(c, d)" as "(a, b, c, d)".
fn cat(str lo, str hi) : str { "{lo.sub(0, lo.len() - 1)}, {hi.sub(1, hi.len())}" }

fn same(ref List<str> bad, str what, str got, str want) {
    if got != want { ref bad.push("{what}: {got} want {want}"); }
}

fn u8h(u8x32 w, int h) : u8x16 {
    let x = w.toArray();
    var [16]u8 a;
    for i in 0..16 { a[i] = x[16 * h + i]; }
    u8x16.fromArray(a)
}

fn i16h(i16x16 w, int h) : i16x8 {
    let x = w.toArray();
    var [8]i16 a;
    for i in 0..8 { a[i] = x[8 * h + i]; }
    i16x8.fromArray(a)
}

fn i32h(i32x8 w, int h) : i32x4 {
    let x = w.toArray();
    i32x4.new(x[4 * h], x[4 * h + 1], x[4 * h + 2], x[4 * h + 3])
}

// wideCheck lists the 32-byte operations that differ from the 16-byte
// ones on each half.
fn wideCheck(int n) : List<str> {
    var List<str> bad = [];
    var [32]u8 ta;
    var [32]u8 ia;
    for i in 0..32 {
        ta[i] = u8.wrap(i * 37 + n);
        ia[i] = u8.wrap(i * i * 11 + (if i % 7 == 0 { 0x80 } else { 0 }));
    }
    let t = u8x32.fromArray(ta);
    let idx = u8x32.fromArray(ia);
    same(ref bad, "u8 shuffle", "{t.shuffle(idx)}", cat("{shuf(u8h(t, 0), u8h(idx, 0))}", "{shuf(u8h(t, 1), u8h(idx, 1))}"));
    var [16]i16 sa;
    var [16]i16 sb;
    for i in 0..16 {
        sa[i] = i16.wrap(i * 4099 * n - (if i % 5 == 0 { 32768 } else { 0 }));
        sb[i] = i16.wrap(if i % 3 == 0 { 0 } else { 30011 * i - 70000 });
    }
    let s = i16x16.fromArray(sa);
    let r = i16x16.fromArray(sb);
    same(ref bad, "i16 sign", "{s.sign(r)}", cat("{i16h(s, 0).sign(i16h(r, 0))}", "{i16h(s, 1).sign(i16h(r, 1))}"));
    same(ref bad, "i16 hadd", "{s.hadd(r)}", cat("{i16h(s, 0).hadd(i16h(r, 0))}", "{i16h(s, 1).hadd(i16h(r, 1))}"));
    let x = i32x8.new(7, -2147483648, 2147483647, i32(-n), 0, 5, -5, 2147483647);
    let y = i32x8.new(-1, -1, 0, -2147483648, 3, 0, -7, 1);
    same(ref bad, "i32 sign", "{x.sign(y)}", cat("{i32h(x, 0).sign(i32h(y, 0))}", "{i32h(x, 1).sign(i32h(y, 1))}"));
    same(ref bad, "i32 hadd", "{x.hadd(y)}", cat("{i32h(x, 0).hadd(i32h(y, 0))}", "{i32h(x, 1).hadd(i32h(y, 1))}"));
    let u = x.asU32x8();
    let v = y.asU32x8();
    same(ref bad, "u32 hadd", "{u.hadd(v)}", cat("{i32h(x, 0).asU32x4().hadd(i32h(y, 0).asU32x4())}", "{i32h(x, 1).asU32x4().hadd(i32h(y, 1).asU32x4())}"));
    bad
}

fn main() unsafe {
    let buf = mem.alloc<u8>(4);
    buf[0] = 3;
    // 3, but not a constant the optimizer sees
    let n = int(buf[0]);
    for l in lines(n) { print(l); }
    // the cached answers stay the same; AVX2 implies SSSE3
    let w = u32x8.native();
    var stable = true;
    for i in 0..3 {
        if u32x8.native() != w || u8x32.native() != w || i16x16.native() != w || i32x8.native() != w { stable = false; }
        if w && !u8x16.ssse3() { stable = false; }
    }
    print("native stable {stable}");
    if u32x8.native() || !core.simdNative() {
        for l in wideCheck(n) { print(l); }
    }
    print("u8x32, i16x16, i32x8 and u32x8 match their halves");
}
