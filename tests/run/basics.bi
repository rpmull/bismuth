// expect output in .out file
type Hp = int in 0..=100;
distinct type EntityId = u16;

enum Team { Red, Blue, Spectator }

enum Shape {
    Circle(f32 r),
    Rect(f32 w, f32 h),
}

struct Player {
    EntityId  id;
    str       name;
    Team      team;
    Hp        hp     = 100;
    EntityId? target = null;
}

impl Player {
    fn isAlive(view self) : bool { self.hp > 0 }
    fn takeHit(ref self, int dmg) {
        self.hp = Hp.clamp(self.hp - dmg);
    }
}

fn area(Shape s) : f32 {
    match s {
        Circle(r) => 3.0 * r * r,
        Rect(w, h) => w * h,
    }
}

fn label(int hp) : str {
    match hp {
        0 => "dead",
        1..=25 => "critical",
        _ => "ok",
    }
}

fn fib(int n) : int { n < 2 ? n : fib(n - 1) + fib(n - 2) }

fn max<T: Ord>(T a, T b) : T { a > b ? a : b }

fn heal(ref Player p, int amount) {
    p.hp = Hp.clamp(p.hp + amount);
}

fn healed(Player p, int amount) : Player {
    p.hp = Hp.clamp(p.hp + amount);
    p
}

fn main() {
    var p = Player { id: 7, name: "ryan", team: Team.Red };
    print("hello {p.name}, hp {p.hp}, alive {p.isAlive()}");
    ref p.takeHit(30);
    print("after hit: {p.hp} {label(p.hp)}");
    heal(ref p, 10);
    let q = healed(p, 50);
    print("p {p.hp} q {q.hp}");
    print("{p}");
    print("fib(20) = {fib(20)}");
    print("max {max(3, 9)} {max(2.5, 1.5)} {max("a", "b")}");
    let shapes = [Shape.Circle(1.0), Shape.Rect(2.0, 3.0)];
    for s in shapes {
        print("area {area(s):.2}");
    }
    var total = 0;
    for i in 0..10 { total += i; }
    for i in 1..=3 { total += i * 100; }
    print("total {total}");
    let t = p.target?.str() ?? "none";
    print("target {t}");
    p.target = 3;
    if p.target != null {
        print("target is {p.target}");
    }
    print("hex {255:x} bin {5:b} pad [{42:>6}] [{3.14159:.3}] {0.5:%}");
}
