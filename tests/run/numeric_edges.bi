// constants agree with run time at the edges (#132, #133), the minimum of
// a signed type is a literal (#136), float to int conversions truncate and
// stop at the true top of the range (#134), and NaN is out of every
// ranged float type (#135)
const u64 BIG = 18446744073709551615;
const Q = BIG / u64(2);
const M = BIG % u64(10);
const SR = BIG >> u64(60);
const LT = BIG > u64(1);
const F = 1 << 70;
const G = 1 << 64;
type Unit = f64 in 0.0..=1.0;
fn id(int x) : int { x }
fn idf(f64 x) : f64 { x }
fn idg(f32 x) : f32 { x }
fn sign(i8 x) : int { match x { -128 => -1, _ => 0 } }
fn main() {
    let b = BIG;
    print("{Q} {M} {SR} {LT}");
    print("{b / u64(2)} {b % u64(10)} {b >> u64(60)} {b > u64(1)}");
    print("{F} {G} {id(1) << id(70)} {id(1) << id(64)}");
    let i8 a = -128;
    let i32 c = -2147483648;
    let int d = -9223372036854775808;
    print("{a} {c} {d} {sign(a)}");
    print("{int.clamp(idf(1e300))} {u64.clamp(idf(1e30))} {int.clamp(idf(-1e300))} {u64.clamp(idf(-5.0))}");
    print("{u8(idf(255.5))} {i8(idf(-128.7))} {i32(idg(-2147483648.0))} {u64(idf(18446744073709549568.0))}");
    print("{u8.check(idf(255.9))} {u8.check(idf(256.0))} {u64.check(idf(18446744073709551616.0))}");
    let nan = idf(0.0) / idf(0.0);
    print("{int.check(nan)} {Unit.check(nan)} {Unit.clamp(nan)} {Unit.check(idf(0.5))}");
}
