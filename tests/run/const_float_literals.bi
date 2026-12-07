// Constants fold as the same expression computes at run time: an integer
// literal given a float type is a float (1 / 3 is 0.333..., not 0), and an
// f32 literal is rounded to f32 before it is used, not after the last step.
const f64 THIRD = 1 / 3;
const f32 HALF = 1 / 2;
const f64 SCALED = 7 / 2 * 2;
const CONV = f64(7 / 2);
const f64 REM = 7 % 2 / 2;
const f64 HUGE = 9223372036854775807 + 1;
const f64 PROD = 4294967296 * 4294967296;
const N = int(f64(9 / 2) * 2.0);
const f32 A = 0.1 * 0.001;
const f32 B = 1e30 * 7.5 * 0.1;
const f32 D = 0.1 + 0.2 + 0.3;

struct S { f64 w = 1 / 4; }

fn main() {
    let f64 third = 1 / 3;
    let f32 half = 1 / 2;
    let f64 scaled = 7 / 2 * 2;
    let conv = f64(7 / 2);
    let f64 rem = 7 % 2 / 2;
    let f64 huge = 9223372036854775807 + 1;
    let f64 prod = 4294967296 * 4294967296;
    let n = int(f64(9 / 2) * 2.0);
    let f32 a = 0.1 * 0.001;
    let f32 b = 1e30 * 7.5 * 0.1;
    let f32 d = 0.1 + 0.2 + 0.3;
    let [N]int xs = [0; N];
    print("const: {THIRD} {HALF} {SCALED} {CONV} {REM} {HUGE} {PROD} {N} {A} {B} {D}");
    print("let:   {third} {half} {scaled} {conv} {rem} {huge} {prod} {n} {a} {b} {d}");
    print("{THIRD == third} {HALF == half} {HUGE == huge} {PROD == prod} {A == a} {B == b} {D == d} {S {}.w} {xs.len}");
}
