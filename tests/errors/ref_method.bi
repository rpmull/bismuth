// error: mark the call with ref
struct P { int hp; }
impl P { fn hit(ref self) -> { self.hp -= 1; } }
fn main() -> {
    var p = P { hp: 3 };
    p.hit();
}
