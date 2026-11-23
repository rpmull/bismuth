// std.core's whole-register byte shifts (shrBytes, shlBytes: psrldq and
// pslldq on x86-64, ext on arm64) and the 8-byte loads and stores of a
// 16-byte vector's low half (loadLo, storeLo: movq, ldr d and str d):
// constant counts (one instruction each), counts known only at run time
// checked against a byte-by-byte model, the other lane types, unaligned
// 8-byte accesses that must not touch the bytes around them, and the
// 32-byte types, which shift each 128-bit half. All print the same.

fn u8s(int base, int step) : u8x16 {
    var [16]u8 a;
    for i in 0..16 { a[i] = u8.wrap(base + step * i); }
    u8x16.fromArray(a)
}

// refShr and refShl are the byte shifts byte by byte.
fn refShr(u8x16 x, int n) : u8x16 {
    let a = x.toArray();
    var [16]u8 r;
    for i in 0..16 { r[i] = if i + n < 16 { a[i + n] } else { 0 }; }
    u8x16.fromArray(r)
}

fn refShl(u8x16 x, int n) : u8x16 {
    let a = x.toArray();
    var [16]u8 r;
    for i in 0..16 { r[i] = if i >= n { a[i - n] } else { 0 }; }
    u8x16.fromArray(r)
}

// cat joins the printed halves "(a, b)" and "(c, d)" as "(a, b, c, d)".
fn cat(str lo, str hi) : str { "{lo.sub(0, lo.len() - 1)}, {hi.sub(1, hi.len())}" }

fn same(ref List<str> bad, str what, str got, str want) {
    if got != want { ref bad.push("{what}: {got} want {want}"); }
}

// wideCheck lists the 32-byte byte shifts that differ from the 16-byte
// ones on each half.
fn wideCheck(int n) : List<str> {
    var List<str> bad = [];
    var [32]u8 xa;
    for i in 0..32 { xa[i] = u8.wrap(i * 7 + n); }
    let x = u8x32.fromArray(xa);
    let lo = x.lo();
    let hi = x.hi();
    same(ref bad, "u8x32 shr 3", "{x.shrBytes(3)}", cat("{lo.shrBytes(3)}", "{hi.shrBytes(3)}"));
    same(ref bad, "u8x32 shl 9", "{x.shlBytes(9)}", cat("{lo.shlBytes(9)}", "{hi.shlBytes(9)}"));
    same(ref bad, "u8x32 shr 16", "{x.shrBytes(16)}", cat("{lo.shrBytes(16)}", "{hi.shrBytes(16)}"));
    let h = x.asI16x16();
    same(ref bad, "i16x16 shl 2", "{h.shlBytes(2)}", cat("{h.lo().shlBytes(2)}", "{h.hi().shlBytes(2)}"));
    let w = x.asI32x8();
    same(ref bad, "i32x8 shr 4", "{w.shrBytes(4)}", cat("{w.lo().shrBytes(4)}", "{w.hi().shrBytes(4)}"));
    let u = x.asU32x8();
    same(ref bad, "u32x8 shl 12", "{u.shlBytes(12)}", cat("{u.lo().shlBytes(12)}", "{u.hi().shlBytes(12)}"));
    // a count known only at run time
    for k in 0..=16 {
        let c = k + n - 3;
        same(ref bad, "u8x32 shr {k}", "{x.shrBytes(c)}", cat("{refShr(lo, k)}", "{refShr(hi, k)}"));
        same(ref bad, "u8x32 shl {k}", "{x.shlBytes(c)}", cat("{refShl(lo, k)}", "{refShl(hi, k)}"));
    }
    bad
}

fn main() unsafe {
    let buf = mem.alloc<u8>(64);
    buf[0] = 3;
    // 3, but not a constant the optimizer sees
    let n = int(buf[0]);
    let t = u8s(5 + n, 10);
    print("t {t}");
    print("shr 0 {t.shrBytes(0)}");
    print("shr 1 {t.shrBytes(1)}");
    print("shr 5 {t.shrBytes(5)}");
    print("shr 8 {t.shrBytes(8)}");
    print("shr 15 {t.shrBytes(15)}");
    print("shr 16 {t.shrBytes(16)}");
    print("shl 0 {t.shlBytes(0)}");
    print("shl 1 {t.shlBytes(1)}");
    print("shl 4 {t.shlBytes(4)}");
    print("shl 8 {t.shlBytes(8)}");
    print("shl 15 {t.shlBytes(15)}");
    print("shl 16 {t.shlBytes(16)}");
    // the intrinsics themselves, and a shift of a shift
    print("intrinsics {core.simdShrBytes(t, 2)} {core.simdShlBytes(t, 14)}");
    print("shr 3 shl 3 {t.shrBytes(3).shlBytes(3)}");
    // counts known only at run time
    var ok = true;
    for k in 0..=16 {
        let c = k + n - 3;
        if "{t.shrBytes(c)}" != "{refShr(t, k)}" || "{t.shlBytes(c)}" != "{refShl(t, k)}" { ok = false; }
    }
    print("run-time counts match the model {ok}");
    // the other lane types move the same bytes
    let w = u32x4.new(0x11223344, 0x55667788, 0x99aabbcc, u32(n));
    print("u32 shr 4 {w.shrBytes(4):x} shl 4 {w.shlBytes(4):x} shr 6 {w.shrBytes(6):x}");
    let h = i16x8.new(-1, 2, -3, 4, -5, 6, -7, i16(n));
    print("i16 shr 2 {h.shrBytes(2)} shl 6 {h.shlBytes(6)}");
    let d = i32x4.new(-7, 2147483647, -2147483648, i32(n));
    print("i32 shr 8 {d.shrBytes(8)} shl 12 {d.shlBytes(12)}");
    // loadLo reads 8 bytes (the high half 0), storeLo writes 8
    for i in 0..56 { buf[8 + i] = u8.wrap(0xa0 + i); }
    let l = u8x16.loadLo(mem.offset(buf, 9));
    print("loadLo {l}");
    print("loadLo u32 {u32x4.loadLo(mem.offset(buf, 12)):x} i16 {i16x8.loadLo(mem.offset(buf, 8))} i32 {i32x4.loadLo(mem.offset(buf, 16))}");
    t.storeLo(mem.offset(buf, 21));
    var stored = StrBuf.new();
    for i in 19..31 { ref stored.write(" {buf[i]}"); }
    print("storeLo{stored.str()}");
    (l + u8x16.splat(u8.wrap(n))).storeLo(mem.offset(buf, 40));
    print("storeLo of a sum {u8x16.load(mem.offset(buf, 38))}");
    w.storeLo(mem.offset(buf, 1));
    d.storeLo(mem.offset(buf, 9));
    print("round trip {u32x4.loadLo(mem.offset(buf, 1)):x} {i32x4.loadLo(mem.offset(buf, 9))} {buf[17]}");
    if u32x8.native() || !core.simdNative() {
        for b in wideCheck(n) { print(b); }
    }
    print("u8x32, i16x16, i32x8 and u32x8 byte shifts match their halves");
}
