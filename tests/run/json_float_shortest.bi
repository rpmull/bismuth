// json writes each float with the fewest significant digits that read back
// as it (as an f32 for f32s), laid out as serde_json does. The digits come
// from std/core/fmt.bi's Ryu; this checks them, byte for byte, against the
// search json used before, kept here as the reference: precisions 1 to 17
// in turn through snprintf's %.*e until strtod reads the text back as the
// value. Random bit patterns (every exponent, subnormals included), values
// from ranges and short decimals, for f64 and f32, and the edges: zeros,
// subnormals, the smallest and largest, powers of ten and of two with their
// neighbours, the positional and exponent thresholds, integers near 2^53
// and 2^24, and f32s exactly halfway between two shortest forms.
import std.encoding.json;
import std.rand;

// reference is the old floatInto in full: NaN and the infinities are null.
fn reference(f64 v, bool is32) : str unsafe {
    if v != v || v > 1.7976931348623157e308 || v < -1.7976931348623157e308 { return "null"; }
    var b = StrBuf.new();
    if v == 0.0 {
        ref b.write(core.bitcast<int>(v) < 0 ? "-0.0" : "0.0");
        return ref b.take();
    }
    var [40]u8 buf;
    let bp = mem.cast<u8>(mem.addr(buf));
    var p = 1;
    var n = 0;
    while p <= 17 {
        n = int(fmtFloatC(bp, 40, core.strData("%.*e"), i32(p - 1), v));
        let back = strtod(bp, mem.null<u8>());
        if is32 {
            if f32(back) == f32(v) { break; }
        } else if back == v {
            break;
        }
        p += 1;
    }
    var [20]u8 dbuf;
    let d = mem.cast<u8>(mem.addr(dbuf));
    var len = 0;
    var i = 0;
    while i < n && bp[i] != 101 {
        let c = bp[i];
        if c >= 48 && c <= 57 { d[len] = c; len += 1; }
        i += 1;
    }
    while len > 1 && d[len - 1] == 48 { len -= 1; }
    var e = 0;
    let neg = i + 1 < n && bp[i + 1] == 45;
    i += 2;
    while i < n {
        e = e * 10 + int(bp[i] - 48);
        i += 1;
    }
    if neg { e = -e; }
    if v < 0.0 { ref b.writeByte(45); }
    let kk = e + 1;
    if len <= kk && kk <= 16 {
        ref b.writeBytes(d, len);
        for z in len..kk { ref b.writeByte(48); }
        ref b.write(".0");
    } else if 0 < kk && kk <= 16 {
        ref b.writeBytes(d, kk);
        ref b.writeByte(46);
        ref b.writeBytes(mem.offset(d, kk), len - kk);
    } else if -5 < kk && kk <= 0 {
        ref b.write("0.");
        for z in kk..0 { ref b.writeByte(48); }
        ref b.writeBytes(d, len);
    } else {
        ref b.writeByte(d[0]);
        if len > 1 {
            ref b.writeByte(46);
            ref b.writeBytes(mem.offset(d, 1), len - 1);
        }
        ref b.write(e < 0 ? "e-" : "e+");
        ref b.write("{e < 0 ? -e : e}");
    }
    ref b.take()
}

struct Tally {
    int checked = 0;
    int differ = 0;

    fn f64(ref self, f64 x) unsafe {
        for v in [x, 0.0 - x] {
            let got = json.encode(v);
            let want = reference(v, false);
            self.checked += 1;
            if got != want {
                self.differ += 1;
                if self.differ <= 20 { print("f64 {core.bitcast<u64>(v):x}: {got}, was {want}"); }
            }
        }
    }

    fn f32(ref self, f32 x) unsafe {
        for v in [x, 0.0 - x] {
            let got = json.encode(v);
            let want = reference(f64(v), true);
            self.checked += 1;
            if got != want {
                self.differ += 1;
                if self.differ <= 20 { print("f32 {core.bitcast<u32>(v):x}: {got}, was {want}"); }
            }
        }
    }
}

fn bump(f64 x, int d) : f64 { core.bitcast<f64>(u64.wrap(int(core.bitcast<u64>(x)) + d)) }

fn bump32(f32 x, int d) : f32 { core.bitcast<f32>(u32.wrap(int(core.bitcast<u32>(x)) + d)) }

fn main() unsafe {
    var t = Tally {};
    // the edges, each with its neighbours two ulps either way
    let f64 zero = 0.0;
    let List<f64> edges = [
        0.0, 1.0 / zero, zero / zero, 5e-324, 1e-323, 4.9406564584124654e-320, 2.2250738585072009e-308,
        2.2250738585072014e-308, 1.7976931348623157e308, 8.98846567431158e307, 0.1, 0.2, 0.3, 1.0 / 3.0,
        3.141592653589793, 1e23, 5e-310, 0.00001, 0.000012345, 0.0000099999, 0.000001, 1e15, 1e16,
        9999999999999998.0, 9999999999999999.0, 1234567890123456.7, 12345678901234567.0, 9.999999999999999e16,
        1e17, 1.5e16, 9007199254740991.0, 9007199254740992.0, 9007199254740993.0, 123456.789,
    ];
    for e in edges {
        for d in -2..=2 { if e == e && e < 1.0 / zero && (e > 0.0 || d >= 0) { ref t.f64(bump(e, d)); } }
        if e != e || e > 1.7976931348623157e308 { ref t.f64(e); }
    }
    for e in -325..=308 {
        let p = "1e{e}".parseFloat().or(0.0);
        for d in -2..=2 { if p > 0.0 && p < 1.0 / zero { ref t.f64(bump(p, d)); } }
    }
    var f64 x = 5e-324;
    while x < 1.7976931348623157e308 {
        for d in -2..=2 { ref t.f64(bump(x, d)); }
        x = x * 2.0;
    }
    let List<f32> edges32 = [
        0.0, 1e-45, 1.1754942e-38, 1.17549435e-38, 3.4028235e38, 0.1, 0.3, 1.0 / 3.0, 3.1415927, 0.00001,
        0.0000099999, 1e10, 16777215.0, 16777216.0, 16777218.0, 33554436.0, 1e15, 1e16, 1e17, 9.999999e15,
        6180.78125, 1341.90625, 42810.5625, 0.0001220703125,
    ];
    for f in edges32 {
        for d in -2..=2 { if f > 0.0 || d >= 0 { ref t.f32(bump32(f, d)); } }
    }
    for e in -45..=38 {
        let p = f32("1e{e}".parseFloat().or(0.0));
        for d in -2..=2 { if p > 0.0 { ref t.f32(bump32(p, d)); } }
    }
    var f32 f = 1e-45;
    while f < 3.4028235e38 {
        for d in -2..=2 { ref t.f32(bump32(f, d)); }
        f = f * 2.0;
    }
    let edgeCount = t.checked;
    // random bit patterns, ranges and short decimals
    var r = rand.Rng.new(720);
    for i in 0..60000 {
        let b = ref r.next() & 0x7fffffffffffffff;
        if b < 0x7ff0000000000000 { ref t.f64(core.bitcast<f64>(b)); }
        let b32 = ref r.next32() & 0x7fffffff;
        if b32 < 0x7f800000 { ref t.f32(core.bitcast<f32>(b32)); }
        ref t.f64(ref r.uniform(0.0, 1000.0));
        ref t.f32(f32(ref r.uniform(0.0, 1000.0)));
        // up to 17 digits times a power of ten: shortest forms of every length
        var u64 top = 1;
        for k in 0..ref r.range(1, 18) { top *= 10; }
        let digits = ref r.below(top);
        let s = "{digits}e{ref r.range(-30, 30)}";
        ref t.f64(s.parseFloat().or(0.0));
        ref t.f32(f32(s.parseFloat().or(0.0)));
    }
    print("{edgeCount} edge values and {t.checked - edgeCount} random ones checked, {t.differ} differ");
    assert(t.differ == 0, "json floats differ from the snprintf search");
}
