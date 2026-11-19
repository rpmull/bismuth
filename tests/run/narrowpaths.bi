// A null check narrows a field path (t.target, t.inner.e) of a local
// variable or copy parameter, as long as the narrowed code can't change
// that variable: no assignment to it or its fields, no ref passes or ref
// method calls on it, and no lambda in the function assigning it.
struct Enemy {
    str name;
    int hp;
}

struct Inner { Enemy? e; }

struct Turret {
    str id;
    Enemy? target;
    Shared<Enemy>? rc;
    Inner inner;
}

impl Inner {
    fn describe(self) : str {
        if self.e != null { "aims at {self.e.name}" } else { "idle" }
    }
}

fn show(Inner t) {
    if t.e != null { print("param {t.e.name}"); }
}

fn firstHp(Inner t) : int {
    if t.e == null { return -1; }
    t.e.hp
}

fn main() {
    let t = Turret {
        id: "t1",
        target: Enemy { name: "orc", hp: 3 },
        rc: new Enemy { name: "rc", hp: 1 },
        inner: Inner { e: Enemy { name: "deep", hp: 9 } },
    };
    if t.target != null {
        print("{t.target.name} {t.target.hp}");
    }
    if t.rc != null { print("rc field {t.rc.name}"); }
    if t.inner.e != null && t.inner.e.hp > 2 { print("nested {t.inner.e.name}"); }
    let s = t.target == null ? "none" : t.target.name;
    print(s);
    show(t.inner);
    print("{firstHp(t.inner)}");
    print(t.inner.describe());
    var idle = Inner { e: null };
    print(idle.describe());
    print("{firstHp(idle)}");
    if idle.e == null {
        idle.e = Enemy { name: "elf", hp: 4 };
    }
    print(idle.describe());
}
