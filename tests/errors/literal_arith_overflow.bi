// Untyped literal arithmetic given a narrow integer type is checked to fit,
// as a single literal is, instead of wrapping (#193).
// error: 6:18: error: 200 does not fit in i8
// error: 8:20: error: 300 does not fit in u8
// error: 9:21: error: -200 does not fit in i8
const i8 L = 100 + 100;
fn main() {
    let u8 y = 200 + 100;
    let i8 z = -100 - 100;
    // fine: the folded values fit
    let i8 a = 100 + 27;
    let u8 b = 255 - 0;
    let i8 c = -100 - 28;
    print("{y} {z} {a} {b} {c} {L}");
}
fn negated() : i8 {
    let i8 n = -(-128);
    -(-127)
}
// error: 17:16: error: 128 does not fit in i8
