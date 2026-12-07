// error: 300 does not fit in u8
const F = true;
fn main() {
    let u8 d = (F ? 200 : 1) + (F ? 100 : 2);
    print("{d}");
}
