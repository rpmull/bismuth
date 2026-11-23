// error: core.simdFAdd needs a struct of four f32 or two f64 fields, got u32x4
fn add(u32x4 a, u32x4 b) : u32x4 { core.simdFAdd(a, b) }

fn main() { print("{add(u32x4.splat(1), u32x4.splat(2))}"); }
