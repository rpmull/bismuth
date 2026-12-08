// Machine-exact integer forms (#805): wrapping arithmetic, division with a
// result for every divisor, shifts by any count, and saturating float
// conversions, the same on every target and build.
fn id<T>(T x) : T { x }
fn main() {
    let i32 mn = id(i32(-2147483648));
    let i32 mx = id(i32(2147483647));
    let u32 umx = id(u32(4294967295));
    print("add {mx.wrapAdd(1)} {umx.wrapAdd(1)} sub {mn.wrapSub(1)} mul {mx.wrapMul(2)} {umx.wrapMul(umx)} neg {mn.wrapNeg()} {id(u8(1)).wrapNeg()}");
    print("div {mn.wrapDiv(-1)} {mn.wrapRem(-1)} {id(i32(7)).wrapDiv(0)} {id(i32(7)).wrapRem(0)} {id(u32(9)).wrapDiv(2)}");
    for n in [0, 1, 31, 32, 33, 63, 64, -1] {
        print("n={n} shl {id(i32(5)).shlWide(n)} shr {mn.shrWide(n)} {id(i32(1024)).shrWide(n)} ushr {umx.shrWide(n)} i64 {id(int(-8)).shrWide(n)} u8 {id(u8(200)).shlWide(n)}");
    }
    print("ftoi {i32.clamp(id(3.0e10))} {i32.clamp(id(-3.0e10))} {i32.clamp(id(0.0) / id(0.0))} {i32.clamp(id(2.5).roundEven())} {i32.clamp(id(-2.7))} {u32.clamp(id(-1.0))} {u32.clamp(id(5.0e9))}");
}
