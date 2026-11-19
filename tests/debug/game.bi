// The program tests/debuginfo_test.go builds with debug information and
// steps through in gdb. Line numbers matter: the test names them.

struct Player {
    str name;
    int hp;
    f32 speed;
}

fn damage(ref Player p, int amount) : int {
    let before = p.hp;
    p.hp = p.hp - amount;
    return before - p.hp;
}

fn sum(int n) : int {
    var total = 0;
    for i in 0..n {
        total = total + i * 2;
    }
    return total;
}

fn main() {
    var p = Player { name: "hero", hp: 100, speed: 1.5 };
    let d = damage(ref p, 30);
    let s = sum(10);
    let ratio = 0.25;
    print("{p.name} {p.hp} {d} {s} {ratio}");
}
