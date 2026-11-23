// error: core.simdShrBytes's byte count must be a constant 0..16
fn shifted(u8x16 a, int n) : u8x16 { core.simdShrBytes(a, n) }

fn main() { print("{shifted(u8x16.splat(1), 3)}"); }
