// std.core's integer SIMD past u32x4's add, sub, bitwise ops, shifts and
// shuffles: the 8-, 16- and 32-bit lane types u8x16, i16x8 and i32x4
// (SSE2 on x86-64, scalars on arm64 and in the interpreter) with wrapping
// and saturating add and sub, multiplies, madd, sad, min, max, compares,
// abs, blend, 16-bit shifts, packs, zips, widening and reinterpreting
// casts, on edge values for saturation and signedness; u32x4's multiply,
// min, max, compares and blend; and their 32-byte AVX2 forms (u8x32,
// i16x16, i32x8, u32x8), each checked against the same operation on its
// two 128-bit halves, with the halves' own lo, hi, withLo, withHi and
// join. An x86-64 CPU without AVX2 runs only the 16-byte forms
// (u32x8.native() is false). All print the same.

fn u8s(view List<int> xs) : [16]u8 {
    var [16]u8 a;
    for i, x in xs { a[i] = u8.wrap(x); }
    a
}

fn bytes() : (u8x16, u8x16) {
    let a = u8x16.fromArray(u8s([0, 1, 2, 127, 128, 129, 200, 255, 10, 20, 30, 40, 50, 60, 250, 255]));
    let b = u8x16.fromArray(u8s([255, 1, 3, 128, 127, 255, 100, 1, 20, 10, 30, 41, 5, 200, 10, 255]));
    (a, b)
}

fn lines8(int n) : List<str> {
    var List<str> out = [];
    let (a, b) = bytes();
    ref out.push("u8 {a} {b} {u8x16.splat(200)} {a.get(7)} {a.get(15)}");
    ref out.push("add {a + b} sub {a - b}");
    ref out.push("addSat {a.addSat(b)} subSat {a.subSat(b)} {b.subSat(a)}");
    ref out.push("min {a.min(b)} max {a.max(b)}");
    ref out.push("eq {a.eq(b)} gt {a.gt(b)} lt {a.lt(b)}");
    ref out.push("blend {a.blend(b, a.gt(b))} {a.and(b)} {a.or(b)} {a.xor(b)}");
    ref out.push("sad {a.sad(b)} {b.sad(a)} {a.sad(a)} {u8x16.splat(255).sad(u8x16.splat(0))}");
    ref out.push("zip {a.zipLo(b)} {a.zipHi(b)}");
    ref out.push("widen {a.widenLo()} {a.widenHi()}");
    ref out.push("as {a.asI16x8()} {a.asI32x4()} {a.asU32x4():x}");
    // a running SAD over rows, as a motion search does
    var acc = u32x4.splat(0);
    var r = a;
    for i in 0..(n + 13) {
        acc = acc + r.sad(b);
        r = r.addSat(u8x16.splat(7)).xor(u8x16.splat(u8.wrap(i)));
    }
    ref out.push("sadloop {acc} {r}");
    out
}

fn lines16(int n) : List<str> {
    var List<str> out = [];
    let a = i16x8.new(0, 1, -1, 32767, -32768, 1000, -1000, 300);
    let b = i16x8.new(32767, 1, -32768, 1, -1, -2000, 30000, 200);
    ref out.push("i16 {a} {b} {i16x8.splat(-2)} {a.get(4)}");
    ref out.push("add {a + b} sub {a - b}");
    ref out.push("addSat {a.addSat(b)} subSat {a.subSat(b)} {b.subSat(a)}");
    ref out.push("mul {a * b} mulHi {a.mulHi(b)} {b.mulHi(b)}");
    ref out.push("madd {a.madd(b)} {b.madd(b)} {i16x8.splat(-32768).madd(i16x8.splat(-32768))}");
    ref out.push("abs {a.abs()} {b.abs()}");
    ref out.push("shl {a.shl(3)} {a.shl(n)} {a.shl(n + 14)} {a.shl(16)}");
    ref out.push("shr {a.shr(3)} {a.shr(n)} {a.shr(n + 14)} {a.shr(15)}");
    ref out.push("sra {a.sra(3)} {a.sra(n)} {a.sra(n + 14)} {a.sra(15)}");
    ref out.push("min {a.min(b)} max {a.max(b)}");
    ref out.push("eq {a.eq(b)} gt {a.gt(b)} lt {a.lt(b)} blend {a.blend(b, a.lt(b))}");
    ref out.push("zip {a.zipLo(b)} {a.zipHi(b)}");
    let p = i16x8.new(-1, 0, 255, 256, 128, -32768, 32767, 7);
    ref out.push("packU8 {p.packU8(a)} {a.packU8(p)}");
    ref out.push("widen {a.widenLo()} {a.widenHi()}");
    ref out.push("as {a.asU8x16()} {a.asI32x4()} {a.asU32x4():x}");
    out
}

fn lines32(int n) : List<str> {
    var List<str> out = [];
    let a = i32x4.new(0, -1, 2147483647, -2147483648);
    let b = i32x4.new(-2147483648, 1, 2, -2147483648);
    let c = i32x4.new(70000, -70000, 32767, -32768);
    let d = i32x4.new(46341, -3, 100000, 65536);
    ref out.push("i32 {a} {b} {i32x4.splat(-5)} {a.get(3)}");
    ref out.push("add {a + b} sub {a - b}");
    ref out.push("mul {a * b} {c * d} {d * d}");
    ref out.push("abs {a.abs()} {c.abs()}");
    ref out.push("shift {c.shl(n)} {c.shr(n)} {c.sra(n)} {c.sra(n + 30)} {a.sra(31)} {a.shr(31)}");
    ref out.push("min {a.min(b)} max {a.max(b)} {c.min(d)} {c.max(d)}");
    ref out.push("eq {a.eq(b)} gt {a.gt(b)} lt {a.lt(b)} blend {c.blend(d, c.gt(d))}");
    ref out.push("pack {c.pack(d)} {a.pack(b)}");
    ref out.push("zip {a.zipLo(c)} {a.zipHi(c)}");
    ref out.push("as {c.asI16x8()} {a.asU32x4():x}");
    let u = u32x4.new(0x80000000, 1, 0xffffffff, 7);
    let v = u32x4.new(1, 0x80000000, 0xfffffffe, 7);
    ref out.push("u32 mul {(u * v):x} {(u32x4.new(0x10000, 65535, 3000000000, 2) * u32x4.new(0x10000, 65537, 3, 0x80000001)):x}");
    ref out.push("u32 min {u.min(v):x} max {u.max(v):x} eq {u.eq(v):x} gt {u.gt(v):x} lt {u.lt(v):x}");
    ref out.push("u32 blend {u.blend(v, u32x4.new(0xffff0000, 0, 0xffffffff, 0x0f0f0f0f)):x}");
    ref out.push("u32 as {u.asU8x16()} {u.asI16x8()} {u.asI32x4()}");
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

// memLines loads at odd offsets, computes and stores.
fn memLines(*u8 buf) : List<str> unsafe {
    var List<str> out = [];
    let x = u8x16.load(mem.offset(buf, 3));
    let y = i16x8.load(mem.offset(buf, 5));
    let z = i32x4.load(mem.offset(buf, 9));
    ref out.push("load {x} {y} {z}");
    x.max(u8x16.splat(100)).store(mem.offset(buf, 20));
    (y.mulHi(y) + y.sra(1)).store(mem.offset(buf, 37));
    z.abs().store(mem.offset(buf, 47));
    ref out.push(checksum(buf));
    out
}

// cat joins the printed halves "(a, b)" and "(c, d)" as "(a, b, c, d)".
fn cat(str lo, str hi) : str { "{lo.sub(0, lo.len() - 1)}, {hi.sub(1, hi.len())}" }

fn same(ref List<str> bad, str what, str got, str want) {
    if got != want { ref bad.push("{what}: {got} want {want}"); }
}

fn u8w(int seed) : u8x32 {
    var [32]u8 a;
    for i in 0..32 { a[i] = u8.wrap(seed * 61 + i * i * 13 + (if i % 5 == 0 { 255 } else { 0 })); }
    u8x32.fromArray(a)
}

fn i16w(int seed) : i16x16 {
    var [16]i16 a;
    for i in 0..16 { a[i] = i16.wrap(seed * 30011 + i * i * 4099 - (if i % 3 == 0 { 32768 } else { 0 })); }
    i16x16.fromArray(a)
}

fn i32w(int seed) : i32x8 {
    var [8]i32 a;
    for i in 0..8 { a[i] = i32.wrap(seed * 1000003 + i * i * i * 99991 * 977 + (if i == 3 { 2147483647 } else { 0 })); }
    i32x8.fromArray(a)
}

// u8h, i16h and i32h are the halves of the same lanes as 16-byte vectors
// (from the arrays, without lo and hi).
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

// wideCheck runs every 32-byte operation and lists those that differ from
// the 16-byte operation on each half.
fn wideCheck(int n, *u8 buf) : List<str> unsafe {
    var List<str> bad = [];
    let a = u8w(1);
    let b = u8w(2);
    let (al, ah, bl, bh) = (u8h(a, 0), u8h(a, 1), u8h(b, 0), u8h(b, 1));
    same(ref bad, "u8 add", "{a + b}", cat("{al + bl}", "{ah + bh}"));
    same(ref bad, "u8 sub", "{a - b}", cat("{al - bl}", "{ah - bh}"));
    same(ref bad, "u8 addSat", "{a.addSat(b)}", cat("{al.addSat(bl)}", "{ah.addSat(bh)}"));
    same(ref bad, "u8 subSat", "{a.subSat(b)}", cat("{al.subSat(bl)}", "{ah.subSat(bh)}"));
    same(ref bad, "u8 min", "{a.min(b)}", cat("{al.min(bl)}", "{ah.min(bh)}"));
    same(ref bad, "u8 max", "{a.max(b)}", cat("{al.max(bl)}", "{ah.max(bh)}"));
    same(ref bad, "u8 eq", "{a.eq(a.max(b))}", cat("{al.eq(al.max(bl))}", "{ah.eq(ah.max(bh))}"));
    same(ref bad, "u8 gt", "{a.gt(b)}", cat("{al.gt(bl)}", "{ah.gt(bh)}"));
    same(ref bad, "u8 lt", "{a.lt(b)}", cat("{al.lt(bl)}", "{ah.lt(bh)}"));
    same(ref bad, "u8 blend", "{a.blend(b, a.gt(b))}", cat("{al.blend(bl, al.gt(bl))}", "{ah.blend(bh, ah.gt(bh))}"));
    same(ref bad, "u8 sad", "{a.sad(b)}", cat("{al.sad(bl)}", "{ah.sad(bh)}"));
    same(ref bad, "u8 zipLo", "{a.zipLo(b)}", cat("{al.zipLo(bl)}", "{ah.zipLo(bh)}"));
    same(ref bad, "u8 zipHi", "{a.zipHi(b)}", cat("{al.zipHi(bl)}", "{ah.zipHi(bh)}"));
    same(ref bad, "u8 lo hi", "{a.lo()} {a.hi()}", "{al} {ah}");
    same(ref bad, "u8 join", "{u8x32.join(bh, al)}", cat("{bh}", "{al}"));
    same(ref bad, "u8 withLo", "{a.withLo(bh)}", cat("{bh}", "{ah}"));
    same(ref bad, "u8 withHi", "{a.withHi(bl)}", cat("{al}", "{bl}"));
    same(ref bad, "u8 as", "{a.asI16x16()} {a.asI32x8()} {a.asU32x8()}", "{cat("{al.asI16x8()}", "{ah.asI16x8()}")} {cat("{al.asI32x4()}", "{ah.asI32x4()}")} {cat("{al.asU32x4()}", "{ah.asU32x4()}")}");
    let s = i16w(3);
    let t = i16w(4);
    let (sl, sh, tl, th) = (i16h(s, 0), i16h(s, 1), i16h(t, 0), i16h(t, 1));
    same(ref bad, "i16 add", "{s + t}", cat("{sl + tl}", "{sh + th}"));
    same(ref bad, "i16 sub", "{s - t}", cat("{sl - tl}", "{sh - th}"));
    same(ref bad, "i16 addSat", "{s.addSat(t)}", cat("{sl.addSat(tl)}", "{sh.addSat(th)}"));
    same(ref bad, "i16 subSat", "{s.subSat(t)}", cat("{sl.subSat(tl)}", "{sh.subSat(th)}"));
    same(ref bad, "i16 mul", "{s * t}", cat("{sl * tl}", "{sh * th}"));
    same(ref bad, "i16 mulHi", "{s.mulHi(t)}", cat("{sl.mulHi(tl)}", "{sh.mulHi(th)}"));
    same(ref bad, "i16 madd", "{s.madd(t)}", cat("{sl.madd(tl)}", "{sh.madd(th)}"));
    same(ref bad, "i16 abs", "{s.abs()}", cat("{sl.abs()}", "{sh.abs()}"));
    same(ref bad, "i16 shl", "{s.shl(5)} {s.shl(n + 14)}", "{cat("{sl.shl(5)}", "{sh.shl(5)}")} {cat("{sl.shl(n + 14)}", "{sh.shl(n + 14)}")}");
    same(ref bad, "i16 shr", "{s.shr(5)} {s.shr(n)}", "{cat("{sl.shr(5)}", "{sh.shr(5)}")} {cat("{sl.shr(n)}", "{sh.shr(n)}")}");
    same(ref bad, "i16 sra", "{s.sra(5)} {s.sra(n)}", "{cat("{sl.sra(5)}", "{sh.sra(5)}")} {cat("{sl.sra(n)}", "{sh.sra(n)}")}");
    same(ref bad, "i16 min", "{s.min(t)}", cat("{sl.min(tl)}", "{sh.min(th)}"));
    same(ref bad, "i16 max", "{s.max(t)}", cat("{sl.max(tl)}", "{sh.max(th)}"));
    same(ref bad, "i16 eq", "{s.eq(s.min(t))}", cat("{sl.eq(sl.min(tl))}", "{sh.eq(sh.min(th))}"));
    same(ref bad, "i16 gt", "{s.gt(t)}", cat("{sl.gt(tl)}", "{sh.gt(th)}"));
    same(ref bad, "i16 lt", "{s.lt(t)}", cat("{sl.lt(tl)}", "{sh.lt(th)}"));
    same(ref bad, "i16 blend", "{s.blend(t, s.lt(t))}", cat("{sl.blend(tl, sl.lt(tl))}", "{sh.blend(th, sh.lt(th))}"));
    same(ref bad, "i16 packU8", "{s.packU8(t)}", cat("{sl.packU8(tl)}", "{sh.packU8(th)}"));
    same(ref bad, "i16 zipLo", "{s.zipLo(t)}", cat("{sl.zipLo(tl)}", "{sh.zipLo(th)}"));
    same(ref bad, "i16 zipHi", "{s.zipHi(t)}", cat("{sl.zipHi(tl)}", "{sh.zipHi(th)}"));
    same(ref bad, "i16 halves", "{s.lo()} {s.hi()} {s.withLo(th)} {s.withHi(tl)} {i16x16.join(th, sl)}", "{sl} {sh} {cat("{th}", "{sh}")} {cat("{sl}", "{tl}")} {cat("{th}", "{sl}")}");
    let x = i32w(5);
    let y = i32w(6);
    let (xl, xh, yl, yh) = (i32h(x, 0), i32h(x, 1), i32h(y, 0), i32h(y, 1));
    same(ref bad, "i32 add", "{x + y}", cat("{xl + yl}", "{xh + yh}"));
    same(ref bad, "i32 sub", "{x - y}", cat("{xl - yl}", "{xh - yh}"));
    same(ref bad, "i32 mul", "{x * y}", cat("{xl * yl}", "{xh * yh}"));
    same(ref bad, "i32 abs", "{x.abs()}", cat("{xl.abs()}", "{xh.abs()}"));
    same(ref bad, "i32 shifts", "{x.shl(n)} {x.shr(n)} {x.sra(n)} {x.sra(7)}", "{cat("{xl.shl(n)}", "{xh.shl(n)}")} {cat("{xl.shr(n)}", "{xh.shr(n)}")} {cat("{xl.sra(n)}", "{xh.sra(n)}")} {cat("{xl.sra(7)}", "{xh.sra(7)}")}");
    same(ref bad, "i32 min", "{x.min(y)}", cat("{xl.min(yl)}", "{xh.min(yh)}"));
    same(ref bad, "i32 max", "{x.max(y)}", cat("{xl.max(yl)}", "{xh.max(yh)}"));
    same(ref bad, "i32 eq", "{x.eq(x.max(y))}", cat("{xl.eq(xl.max(yl))}", "{xh.eq(xh.max(yh))}"));
    same(ref bad, "i32 gt", "{x.gt(y)}", cat("{xl.gt(yl)}", "{xh.gt(yh)}"));
    same(ref bad, "i32 lt", "{x.lt(y)}", cat("{xl.lt(yl)}", "{xh.lt(yh)}"));
    same(ref bad, "i32 blend", "{x.blend(y, x.gt(y))}", cat("{xl.blend(yl, xl.gt(yl))}", "{xh.blend(yh, xh.gt(yh))}"));
    same(ref bad, "i32 pack", "{x.pack(y)}", cat("{xl.pack(yl)}", "{xh.pack(yh)}"));
    same(ref bad, "i32 zip", "{x.zipLo(y)} {x.zipHi(y)}", "{cat("{xl.zipLo(yl)}", "{xh.zipLo(yh)}")} {cat("{xl.zipHi(yl)}", "{xh.zipHi(yh)}")}");
    same(ref bad, "i32 halves", "{x.lo()} {x.hi()} {x.withLo(yh)} {x.withHi(yl)} {i32x8.join(yh, xl)}", "{xl} {xh} {cat("{yh}", "{xh}")} {cat("{xl}", "{yl}")} {cat("{yh}", "{xl}")}");
    let u = x.asU32x8();
    let v = y.asU32x8();
    let (ul, uh, vl, vh) = (xl.asU32x4(), xh.asU32x4(), yl.asU32x4(), yh.asU32x4());
    same(ref bad, "u32 mul", "{u * v}", cat("{ul * vl}", "{uh * vh}"));
    same(ref bad, "u32 min", "{u.min(v)}", cat("{ul.min(vl)}", "{uh.min(vh)}"));
    same(ref bad, "u32 max", "{u.max(v)}", cat("{ul.max(vl)}", "{uh.max(vh)}"));
    same(ref bad, "u32 eq", "{u.eq(u.min(v))}", cat("{ul.eq(ul.min(vl))}", "{uh.eq(uh.min(vh))}"));
    same(ref bad, "u32 gt", "{u.gt(v)}", cat("{ul.gt(vl)}", "{uh.gt(vh)}"));
    same(ref bad, "u32 lt", "{u.lt(v)}", cat("{ul.lt(vl)}", "{uh.lt(vh)}"));
    same(ref bad, "u32 blend", "{u.blend(v, u.lt(v))}", cat("{ul.blend(vl, ul.lt(vl))}", "{uh.blend(vh, uh.lt(vh))}"));
    same(ref bad, "u32 halves", "{u.lo()} {u.hi()} {u.withLo(vh)} {u.withHi(vl)} {u32x8.join(vh, ul)}", "{ul} {uh} {cat("{vh}", "{uh}")} {cat("{ul}", "{vl}")} {cat("{vh}", "{ul}")}");
    // a 128-bit half stored on its own, at an odd address
    fill(buf);
    u.hi().store(mem.offset(buf, 7));
    same(ref bad, "u32 hi store", "{u32x4.load(mem.offset(buf, 7))} {buf[6]} {buf[23]}", "{uh} {u8.wrap(6 * 37 + 1)} {u8.wrap(23 * 37 + 1)}");
    // a vector carried around a loop
    var acc = u32x8.splat(0);
    var accl = u32x4.splat(0);
    var acch = u32x4.splat(0);
    var r = a;
    for i in 0..(n + 13) {
        acc = acc + r.sad(b);
        accl = accl + u8h(r, 0).sad(bl);
        acch = acch + u8h(r, 1).sad(bh);
        r = r.addSat(u8x32.splat(7)).xor(u8x32.splat(u8.wrap(i)));
    }
    same(ref bad, "sad loop", "{acc}", cat("{accl}", "{acch}"));
    bad
}

fn main() unsafe {
    let buf = mem.alloc<u8>(64);
    fill(buf);
    // 3 (38 - 35), but not a constant the optimizer sees
    let n = int(buf[1]) - 35;
    for l in lines8(n) { print(l); }
    for l in lines16(n) { print(l); }
    for l in lines32(n) { print(l); }
    for l in memLines(buf) { print(l); }
    // 32 bytes run where they can: AVX2, or scalars (arm64, the interpreter)
    if u32x8.native() || !core.simdNative() {
        for l in wideCheck(n, buf) { print(l); }
    }
    print("u8x32, i16x16, i32x8 and u32x8 match their halves");
}
