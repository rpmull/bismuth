// std.core's u32x8 (the core.simd* intrinsics on eight lanes: AVX2 on
// x86-64): every operation on constants and loaded values, rotates (by
// whole bytes: vpshufb) and shifts by constant and computed amounts, the
// shuffles within and across 128-bit halves, a vector carried around a
// loop, unaligned loads and stores, each checked against the same
// operations on the two u32x4 halves. An x86-64 CPU without AVX2 runs
// only the halves (u32x8.native() is false); arm64 and the interpreter
// run the eight lanes as scalars. All print the same.

// Halves is a u32x8 as its low and high u32x4s.
struct Halves {
    u32x4 lo;
    u32x4 hi;
}

fn h(u32x4 lo, u32x4 hi) : Halves { Halves { lo: lo, hi: hi } }

fn add(Halves a, Halves b) : Halves { h(a.lo + b.lo, a.hi + b.hi) }
fn sub(Halves a, Halves b) : Halves { h(a.lo - b.lo, a.hi - b.hi) }
fn hxor(Halves a, Halves b) : Halves { h(a.lo.xor(b.lo), a.hi.xor(b.hi)) }
fn hand(Halves a, Halves b) : Halves { h(a.lo.and(b.lo), a.hi.and(b.hi)) }
fn hor(Halves a, Halves b) : Halves { h(a.lo.or(b.lo), a.hi.or(b.hi)) }
fn shl(Halves a, int n) : Halves { h(a.lo.shl(n), a.hi.shl(n)) }
fn shr(Halves a, int n) : Halves { h(a.lo.shr(n), a.hi.shr(n)) }
fn rotl(Halves a, int n) : Halves { h(a.lo.rotl(n), a.hi.rotl(n)) }

fn show(Halves a) : str {
    "({a.lo.x:x}, {a.lo.y:x}, {a.lo.z:x}, {a.lo.w:x}, {a.hi.x:x}, {a.hi.y:x}, {a.hi.z:x}, {a.hi.w:x})"
}

fn mixH(Halves a, Halves b, int n) : Halves {
    var x = a;
    var y = b;
    for i in 0..n {
        x = add(x, y);
        y = rotl(hxor(y, x), 7);
        x = sub(rotl(x, 16), shr(y, 3));
        y = rotl(hor(hand(y, x), shl(y, 5)), 8);
    }
    let zl = h(x.lo.zipLo(y.lo), x.hi.zipLo(y.hi));
    let zh = h(x.lo.zipHi(y.lo), x.hi.zipHi(y.hi));
    let l6 = h(x.lo.lo64(y.lo), x.hi.lo64(y.hi));
    let h6 = h(y.lo.hi64(x.lo), y.hi.hi64(x.hi));
    add(add(zl, hxor(zh, l6)), add(h6, hxor(h(x.lo, y.lo), h(y.hi, x.hi))))
}

// halvesLines computes every line with Halves.
fn halvesLines(view List<u32> w, int n, *u8 buf) : List<str> unsafe {
    var List<str> out = [];
    let a = h(u32x4.new(w[0], w[1], w[2], w[3]), u32x4.new(w[4], w[5], w[6], w[7]));
    let b = h(u32x4.splat(0x9e3779b9), u32x4.splat(0x9e3779b9));
    let c = h(u32x4.new(10, 11, 12, 13), u32x4.new(14, 15, 16, 17));
    ref out.push("{show(a)} {show(b)}");
    ref out.push("{show(add(a, b))} {show(sub(a, b))} {show(hxor(a, b))} {show(hand(a, b))} {show(hor(a, b))}");
    ref out.push("{show(shl(a, 4))} {show(shr(a, 4))} {show(rotl(a, 8))} {show(rotl(a, 16))} {show(rotl(a, 24))} {show(rotl(a, 0))} {show(shl(a, 33))}");
    let zl = h(a.lo.zipLo(c.lo), a.hi.zipLo(c.hi));
    let zh = h(a.lo.zipHi(c.lo), a.hi.zipHi(c.hi));
    let l6 = h(a.lo.lo64(c.lo), a.hi.lo64(c.hi));
    let h6 = h(a.lo.hi64(c.lo), a.hi.hi64(c.hi));
    ref out.push("{show(zl)} {show(zh)} {show(l6)} {show(h6)} {show(h(a.lo, c.lo))} {show(h(a.hi, c.hi))}");
    ref out.push("{show(rotl(a, n + 10))} {show(shr(a, n))}");
    ref out.push(show(mixH(a, b, 1000)));
    let v = h(u32x4.load(mem.offset(buf, 3)), u32x4.load(mem.offset(buf, 19)));
    ref out.push(show(v));
    let s = add(v, a);
    s.lo.store(mem.offset(buf, 17));
    s.hi.store(mem.offset(buf, 33));
    ref out.push(checksum(buf));
    out
}

fn mix(u32x8 a, u32x8 b, int n) : u32x8 {
    var x = a;
    var y = b;
    for i in 0..n {
        x = x + y;
        y = y.xor(x).rotl(7);
        x = x.rotl(16) - y.shr(3);
        y = y.and(x).or(y.shl(5)).rotl(8);
    }
    x.zipLo(y) + x.zipHi(y).xor(x.lo64(y)) + y.hi64(x) + x.lo128(y).xor(y.hi128(x))
}

// wideLines computes every line with u32x8 (only where it runs).
fn wideLines(view List<u32> w, int n, *u8 buf) : List<str> unsafe {
    var List<str> out = [];
    let a = u32x8.new(w[0], w[1], w[2], w[3], w[4], w[5], w[6], w[7]);
    let b = u32x8.splat(0x9e3779b9);
    let c = u32x8.new(10, 11, 12, 13, 14, 15, 16, 17);
    ref out.push("{a:x} {b:x}");
    ref out.push("{(a + b):x} {(a - b):x} {a.xor(b):x} {a.and(b):x} {a.or(b):x}");
    ref out.push("{a.shl(4):x} {a.shr(4):x} {a.rotl(8):x} {a.rotl(16):x} {a.rotl(24):x} {a.rotl(0):x} {a.shl(33):x}");
    ref out.push("{a.zipLo(c):x} {a.zipHi(c):x} {a.lo64(c):x} {a.hi64(c):x} {a.lo128(c):x} {a.hi128(c):x}");
    ref out.push("{a.rotl(n + 10):x} {a.shr(n):x}");
    ref out.push("{mix(a, b, 1000):x}");
    let v = u32x8.load(mem.offset(buf, 3));
    ref out.push("{v:x}");
    (v + a).store(mem.offset(buf, 17));
    ref out.push(checksum(buf));
    out
}

fn checksum(*u8 buf) : str unsafe {
    var s = 0;
    for i in 0..64 { s = s * 31 + int(buf[i]); }
    "{s}"
}

fn fill(*u8 buf) unsafe {
    for i in 0..64 { buf[i] = u8.wrap(i * 37 + 1); }
}

fn main() unsafe {
    let List<u32> w = [0x01234567, 0x89abcdef, 0xdeadbeef, 0xffffffff, 1, 2, 3, 0x80000000];
    var n = 0;
    for i in 0..3 { n += i; }
    let buf = mem.alloc<u8>(64);
    fill(buf);
    let want = halvesLines(w, n, buf);
    for l in want { print(l); }
    // eight lanes run where they can: AVX2, or scalars (arm64)
    var same = true;
    if u32x8.native() || !core.simdNative() {
        fill(buf);
        same = wideLines(w, n, buf) == want;
    }
    print("u32x8 matches its halves {same}");
}
