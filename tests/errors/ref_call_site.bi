// error: takes a reference: pass `ref p`
struct P { int hp; }
fn heal(ref P p, int n) -> { p.hp += n; }
fn main() -> {
    var p = P { hp: 1 };
    heal(p, 10);
}
