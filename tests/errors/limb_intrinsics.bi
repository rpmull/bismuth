// error: type mismatch: expected u64, got i32
// error: core.addCarry takes 3 argument(s)
// error: core.mulHi takes 2 argument(s)
fn main() {
    let i32 a = 3;
    let x = core.mulHi(a, u64(5));
    let (s, c) = core.addCarry(u64(1), u64(2));
    let y = core.mulHi(u64(1));
}
