// A ternary in a constant or a field default sees the module's names:
// other constants and conversions in its arms.
const DEBUG = false;
const u16 LO = 5;
const u16 HI = 6;
const B = DEBUG ? LO : HI;
const D = !DEBUG ? u16(50) : u16(60);

struct S { u16 port = DEBUG ? u16(8080) : HI; }

fn main() {
    print("{B} {D} {S {}}");
}
