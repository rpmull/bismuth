// sum and compound assignment on ranged types check the result on the way
// in (#139); parseInt refuses values outside int (#138)
type Hp = int in 0..=100;
type Unit = f32 in 0.0..=1.0;
fn main() {
    let List<Hp> hs = [7, 90];
    print("{hs.sum()}");
    let List<Unit> us = [0.25, 0.5];
    print("{us.sum()}");
    var Hp hp = 40;
    let Hp dmg = 15;
    hp -= dmg;
    hp += dmg * 2;
    print("{hp}");
    for s in ["9223372036854775807", "-9223372036854775808", "9223372036854775808", "-9223372036854775809", "99999999999999999999", "0xFFFFFFFFFFFFFFFF", "0x1FFFFFFFFFFFFFFFF", "-0x10", "1_000"] {
        print("{s} {s.parseInt()}");
    }
}
