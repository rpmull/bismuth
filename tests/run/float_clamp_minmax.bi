// Float min, max and clamps keep their values where the compiler emits
// them as minss/maxss (x86-64) and where T.clamp of a float is the larger
// of the value and the low bound, the smaller of that and the high bound,
// then one truncating conversion: NaN, zeros of either sign, infinities,
// values a fraction past each bound, for every integer width and for
// ranged types above, below and across zero.
type Hp = int in 10..=100;
type Depth = int in -40..=-5;
type Offset = i16 in -300..=300;
type Big = int in 0..=20000000;

@noinline
fn lo(f32 a, f32 b) : f32 { a < b ? a : b }
@noinline
fn hi(f32 a, f32 b) : f32 { a > b ? a : b }
@noinline
fn loX(f32 a, f32 b) : f32 { a > b ? b : a }
@noinline
fn hiX(f32 a, f32 b) : f32 { a < b ? b : a }
@noinline
fn lo64(f64 a, f64 b) : f64 { a < b ? a : b }
@noinline
fn hi64(f64 a, f64 b) : f64 { a > b ? a : b }
@noinline
fn unit(f32 v) : f32 { v.clampTo(0.0, 1.0) }
@noinline
fn floor0(f32 v) : f32 { v < 0.0 ? 0.0 : v }

fn bits(f32 v) : str { unsafe { "{core.bitcast<u32>(v):08x}" } }
fn bits64(f64 v) : str { unsafe { "{core.bitcast<u64>(v):016x}" } }

@noinline
fn ints(f32 v) : str {
    "{u8.clamp(v)} {i8.clamp(v)} {u16.clamp(v)} {i16.clamp(v)} {u32.clamp(v)} {i32.clamp(v)} {u64.clamp(v)} {i64.clamp(v)} {int.clamp(v)}"
}
@noinline
fn ints64(f64 v) : str {
    "{u8.clamp(v)} {i8.clamp(v)} {u16.clamp(v)} {i16.clamp(v)} {u32.clamp(v)} {i32.clamp(v)} {u64.clamp(v)} {i64.clamp(v)} {int.clamp(v)}"
}
@noinline
fn ranged(f32 v) : str { "{Hp.clamp(v)} {Depth.clamp(v)} {Offset.clamp(v)} {Big.clamp(v)}" }
@noinline
fn ranged64(f64 v) : str { "{Hp.clamp(v)} {Depth.clamp(v)} {Offset.clamp(v)} {Big.clamp(v)}" }

fn main() {
    let nan = unsafe { core.bitcast<f32>(u32(0x7fc00000)) };
    let inf = unsafe { core.bitcast<f32>(u32(0x7f800000)) };
    let List<f32> fs = [0.0, -0.0, 1.0, -1.0, 0.5, -0.5, 2.5, 255.0, 255.5, 256.0, -128.5, -129.0, 1e10, -1e10, inf, -inf, nan];
    for a in fs {
        var row = StrBuf.new();
        for b in fs { ref row.write("{bits(lo(a, b))} {bits(hi(a, b))} {bits(loX(a, b))} {bits(hiX(a, b))} "); }
        print("{bits(a)}: {row.str()}");
    }
    for a in fs { print("unit {bits(a)}: {bits(unit(a))} {bits(floor0(a))}"); }
    let nan64 = unsafe { core.bitcast<f64>(u64(0x7ff8000000000000)) };
    let List<f64> ds = [0.0, -0.0, 1.5, -1.5, 1e300, -1e300, nan64];
    for a in ds {
        var row = StrBuf.new();
        for b in ds { ref row.write("{bits64(lo64(a, b))} {bits64(hi64(a, b))} "); }
        print("{bits64(a)}: {row.str()}");
    }
    let List<f32> cs = [0.0, -0.0, 0.4, -0.4, 0.99, -0.99, 1.0, -1.0, 9.5, 10.0, 10.9, 99.9, 100.0, 100.5, 101.0, -4.5, -5.0, -5.5,
        -39.9, -40.0, -40.5, -41.0, 127.0, 127.9, 128.0, -128.0, -128.9, -129.0, 254.9, 255.0, 255.9, 256.0, 299.9, 300.5, -300.9,
        -301.0, 32767.5, 32768.0, -32768.5, -32769.0, 65535.5, 65536.0, 16777216.0, 19999999.0, 20000000.0, 20000002.0, 2147483520.0,
        2147483648.0, -2147483648.0, -2147483904.0, 4294967040.0, 4294967296.0, 9.2233715e18, 9.223372e18, -9.223372e18,
        -9.223373e18, 1.8446743e19, 1.8446744e19, 3e38, -3e38, inf, -inf, nan];
    for v in cs {
        print("{bits(v)}: {ints(v)} | {ranged(v)}");
        print("{bits(v)} as f64: {ints64(f64(v))} | {ranged64(f64(v))}");
    }
    let List<f64> ws = [2147483647.5, 2147483648.0, -2147483648.9, -2147483649.0, 4294967295.9, 4294967296.0, 20000000.5,
        9007199254740993.0, 9.223372036854775e18, 9.223372036854776e18, -9.223372036854776e18, -9.223372036854778e18,
        1.8446744073709550e19, 1.8446744073709552e19, 1e300, -1e300, nan64];
    for v in ws { print("{bits64(v)}: {ints64(v)} | {ranged64(v)}"); }
}
