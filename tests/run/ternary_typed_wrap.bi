// Arithmetic on typed operands wraps whatever chose them: ternaries
// between u8 constants are not untyped literal arithmetic, whose folded
// value would have to fit.
const F = true;
const u8 LO = 47;
const u8 HI = 127;

fn main() {
    let u8 a = LO - HI;
    let b = (F ? LO : HI) - (F ? HI : LO);
    let u8 c = (F ? LO : HI) - (F ? HI : LO);
    let u8 d = (F ? 200 : 1) - (F ? 100 : 2);
    print("{a} {b} {c} {d}");
}
