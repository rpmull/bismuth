// Integers of 8 and 16 bits as f32 and f64, and back.
@noinline
fn mix(u8 a, i16 b, u16 c, i8 d) : f32 { f32(a) + f32(b) * 2.0 + f32(c) * 4.0 + f32(d) }
@noinline
fn share(u8 a) : f32 { f32(a) / 255.0 }
@noinline
fn total(view List<u8> a) : f32 {
    var s = 0.0;
    for x in a { s += f32(x); }
    s
}
@noinline
fn wide(u8 a, i16 b, u16 c, i8 d) : f64 { f64(a) + f64(b) * 2.0 + f64(c) * 4.0 + f64(d) }
@noinline
fn back(f32 x) : (u8, i8, i16, u16) { (u8(x), i8(x), i16(x), u16(x)) }

fn main() {
    print("{mix(1, -2, 3, -4)} {mix(255, -32768, 65535, -128)} {share(51)} {total([1, 2, 3, 250])}");
    print("{wide(1, -2, 3, -4)} {wide(255, -32768, 65535, -128)} {back(100.9)}");
}
