// A ranged place passed by ref to a parameter of its base type could be
// given any value of that type, outside the range (#190).
// error: type mismatch: expected i64, got Hp
type Hp = int in 0..=100;

fn setInt(ref int x) { x = 5000; }

fn main() {
    var Hp h = 50;
    setInt(ref h);
    print("{h}");
}
