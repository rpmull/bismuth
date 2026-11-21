// fromBytes refuses bytes that are not a value of a field's type: a
// ranged value out of range, an enum tag no variant has, a bool other
// than 0 or 1, in nested structs and arrays too (#131)
type Pct = u8 in 0..=100;
type Temp = i16 in -50..=150;
type Unit = f32 in 0.0..=1.0;
enum Dir { N, E, S, W }
struct Inner packed { Dir d; bool on; }
struct Rec packed { Pct p; [2]Inner ins; Temp t; Unit u; u8 any; }
struct Be packed(be) { Temp t; }
fn main() {
    let List<u8> good = [100, 3, 0, 0, 0, 0, 1, 0, 0, 0, 0, 206, 255, 0, 0, 128, 63, 255];
    print("{Rec.fromBytes(good)}");
    var bad = good.clone();
    bad[0] = 101;
    print("{Rec.fromBytes(bad)}");
    bad = good.clone();
    bad[5] = 4;
    print("{Rec.fromBytes(bad)}");
    bad = good.clone();
    bad[10] = 2;
    print("{Rec.fromBytes(bad)}");
    bad = good.clone();
    bad[11] = 205;
    print("{Rec.fromBytes(bad)}");
    bad = good.clone();
    bad[16] = 192;
    print("{Rec.fromBytes(bad)}");
    let List<u8> nan = [100, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 192, 127, 0];
    print("{Rec.fromBytes(nan)}");
    let List<u8> short = [1, 2, 3];
    print("{Rec.fromBytes(short)}");
    let List<u8> b1 = [0, 150];
    let List<u8> b2 = [0, 151];
    print("{Be.fromBytes(b1)} {Be.fromBytes(b2)}");
}
