// error: comptime assert failed (14 == 16)
struct S packed { u16 a; vec3 b; }
comptime assert sizeof(S) == 16;
fn main() -> {}
