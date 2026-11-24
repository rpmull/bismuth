// std.core's 64-bit lane vectors u64x2 and u64x4 (paddq, psubq, pmuludq,
// psllq and psrlq on x86-64; general registers on arm64 and in the
// interpreter): every operation against the same arithmetic on u64s, with
// shift counts that are constants (one instruction each) and counts known
// only at run time (taken mod 64), and the zips, halves and casts that move
// 64-bit lanes. u64x4 runs where it can (AVX2, or scalars) and must match
// its halves. All print the same.

const VALS = [0u64, 1u64, 0xffffffffu64, 0x100000000u64, 0x3ffffffu64, 0x0123456789abcdefu64, 0xfedcba9876543210u64, 0x8000000000000000u64, 0xffffffffffffffffu64, 0x00000000deadbeefu64];

fn same(ref List<str> bad, str what, u64 got, u64 want) {
    if got != want { ref bad.push("{what}: {got:x} want {want:x}"); }
}

fn lo32(u64 x) : u64 { x & 0xffffffff }

// pairCheck checks u64x2's operations on (x, y) and (y, x) against u64
// arithmetic, with shift count n known only at run time.
fn pairCheck(ref List<str> bad, u64 x, u64 y, int n) {
    let a = u64x2.new(x, y);
    let b = u64x2.new(y, x);
    let s = a + b;
    let d = a - b;
    let m = a.mulLo32(b);
    same(ref bad, "add", s.get(0), x + y);
    same(ref bad, "add", s.get(1), y + x);
    same(ref bad, "sub", d.get(0), x - y);
    same(ref bad, "sub", d.get(1), y - x);
    same(ref bad, "mulLo32", m.get(0), lo32(x) * lo32(y));
    same(ref bad, "mulLo32", m.get(1), lo32(y) * lo32(x));
    let k = n % 64;
    same(ref bad, "shl {n}", a.shl(n).get(0), x << u64(k));
    same(ref bad, "shr {n}", a.shr(n).get(1), y >> u64(k));
    same(ref bad, "shl 26", a.shl(26).get(0), x << 26);
    same(ref bad, "shr 26", a.shr(26).get(1), y >> 26);
    same(ref bad, "shl 63", a.shl(63).get(1), y << 63);
    same(ref bad, "shr 40", a.shr(40).get(0), x >> 40);
    same(ref bad, "shr 0", a.shr(0).get(0), x);
    let z = a.zipLo(b);
    same(ref bad, "zipLo", z.get(0), x);
    same(ref bad, "zipLo", z.get(1), y);
    let h = a.zipHi(b);
    same(ref bad, "zipHi", h.get(0), y);
    same(ref bad, "zipHi", h.get(1), x);
    // the 26-bit limb split of a Poly1305 block (lo = x, hi = y)
    let mask = u64x2.splat(0x3ffffff);
    let l2 = a.shr(52).or(b.shl(12)).and(mask);
    same(ref bad, "limb", l2.get(0), ((x >> 52) | (y << 12)) & 0x3ffffff);
}

// quadCheck checks u64x4 against its halves (u64x2) and against u64s.
fn quadCheck(ref List<str> bad, u64 x, u64 y, u64 z, u64 w, int n) {
    let a = u64x4.new(x, y, z, w);
    let b = u64x4.new(w, z, y, x);
    let r = (a + b).mulLo32(a - b).shr(n).xor(a.shl(n + 1));
    let rl = (a.lo() + b.lo()).mulLo32(a.lo() - b.lo()).shr(n).xor(a.lo().shl(n + 1));
    let rh = (a.hi() + b.hi()).mulLo32(a.hi() - b.hi()).shr(n).xor(a.hi().shl(n + 1));
    let k = u64(n % 64);
    let k1 = u64((n + 1) % 64);
    let xs = [x, y, z, w];
    let ys = [w, z, y, x];
    for i in 0..4 {
        let want = (lo32(xs[i] + ys[i]) * lo32(xs[i] - ys[i])) >> k ^ (xs[i] << k1);
        same(ref bad, "u64x4 lane {i}", r.get(i), want);
    }
    same(ref bad, "u64x4 lo", r.get(0), rl.get(0));
    same(ref bad, "u64x4 lo", r.get(1), rl.get(1));
    same(ref bad, "u64x4 hi", r.get(2), rh.get(0));
    same(ref bad, "u64x4 hi", r.get(3), rh.get(1));
    let zl = a.zipLo(b);
    let zh = a.zipHi(b);
    let l = a.lo128(b);
    let h = a.hi128(b);
    let got = [zl.get(0), zl.get(1), zl.get(2), zl.get(3), zh.get(0), zh.get(1), zh.get(2), zh.get(3), l.get(0), l.get(1), l.get(2), l.get(3), h.get(0), h.get(1), h.get(2), h.get(3)];
    let want = [x, w, z, y, y, z, w, x, x, y, w, z, z, w, y, x];
    for i in 0..16 { same(ref bad, "u64x4 shuffle {i}", got[i], want[i]); }
    let j = u64x4.join(a.hi(), a.lo());
    same(ref bad, "join", j.get(0), z);
    same(ref bad, "join", j.get(3), y);
    let c = (a - b).shr(32).asU32x8().asU64x4();
    same(ref bad, "cast", c.get(2), (z - y) >> 32);
}

fn main() unsafe {
    var List<str> bad = [];
    var n = 0;
    for i, x in VALS {
        for j, y in VALS {
            n = (i * 7 + j * 13) % 70;
            pairCheck(ref bad, x, y, n);
        }
    }
    print("u64x2: {bad.len()} wrong");
    for e in bad { print(e); }
    let v = u64x2.new(0x0123456789abcdef, 3);
    print("{v:x} {v.mulLo32(v):x} {v.shl(4):x} {(v - u64x2.splat(4)):x}");
    // load and store: two little-endian u64s, any alignment
    let buf = mem.alloc<u8>(40);
    for i in 0..40 { buf[i] = u8.wrap(i * 29 + 3); }
    let l = u64x2.load(mem.offset(buf, 3));
    print("{l:x}");
    (l + l).store(mem.offset(buf, 21));
    print("{u64x2.load(mem.offset(buf, 21)):x}");
    // four lanes where they can run: AVX2, or scalars
    var List<str> qbad = [];
    if u64x4.native() || !core.simdNative() {
        var k = 0;
        while k + 3 < VALS.len {
            quadCheck(ref qbad, VALS[k], VALS[k + 1], VALS[k + 2], VALS[k + 3], k * 9 + n);
            quadCheck(ref qbad, VALS[k + 3], VALS[k], VALS[k + 1], VALS[k + 2], 26 + k);
            k += 1;
        }
        var [4]u64 want;
        for i in 0..4 { want[i] = mem.cast<u64>(mem.offset(buf, 1 + 8 * i))[0]; }
        let q = u64x4.load(mem.offset(buf, 1));
        q.shr(8).store(buf);
        for i in 0..4 {
            same(ref qbad, "u64x4 load", q.get(i), want[i]);
            same(ref qbad, "u64x4 store", mem.cast<u64>(mem.offset(buf, 8 * i))[0], want[i] >> 8);
        }
    }
    print("u64x4: {qbad.len()} wrong");
    for e in qbad { print(e); }
}
