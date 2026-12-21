// error: core.bitcast<f64> takes a value of 64 bits, not a u32
// error: core.bitcast<u32> takes a value of 32 bits, not a f64

// A bitcast between numbers keeps one width: a narrower or wider value says
// which bits it means first. A bare literal takes the width it is cast to.
fn main() {
    let u32 x = 5;
    let d = core.bitcast<f64>(x);
    let w = core.bitcast<u32>(d);
    let ok = core.bitcast<f64>(u64(x));
    let lit = core.bitcast<f32>(0x3f800000);
    print("{d} {w} {ok} {lit}");
}
