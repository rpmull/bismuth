// Typed constant arithmetic wraps to its type, as at run time, before a
// conversion checks that it fits (D + D is the i8 -56, which u8(x) would
// panic on); untyped arithmetic is still checked whole.
// error: -56 does not fit in u8; use u8.wrap(x)
// error: 300 does not fit in u8; use u8.wrap(x) for wrapping or u8.clamp(x)
const i8 D = 100;

fn main() {
    let a = u8(D + D);
    let b = u8(100 + 200);
    print("{a} {b}");
}
