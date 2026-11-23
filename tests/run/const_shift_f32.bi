// constants shift with the count modulo the operand's width and round
// f32 arithmetic each step, as the same expressions do at run time
const u8 C8 = 1 << 9;
const i32 B32 = 1 << 40;
const u16 S16 = 3 << 17;
const u8 ONE = 1;
const SHL = ONE << 9;
const u32 R32 = 0x80000000 >> 33;
const f32 G = 16777216.0 + 1.0 + 1.0;
const f32 H = 0.1 + 0.2;

fn main() {
    let u8 v = 1 << 9;
    let i32 b = 1 << 40;
    let u16 s = 3 << 17;
    let u8 one = 1;
    let u32 big = 0x80000000;
    let n = 33;
    print("{C8} {B32} {S16} {SHL} {R32}");
    print("{v} {b} {s} {one << 9} {big >> u32(n)}");
    let f32 x = 16777216.0 + 1.0 + 1.0;
    let f32 y = 0.1 + 0.2;
    print("{G} {x} {G == x} {H == y}");
}
