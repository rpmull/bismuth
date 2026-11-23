// A Shared<T> handle passes as a view T (or a view of a struct T
// extends): the callee reads the object itself, with no copy, and a
// temporary handle lives until the call is done.
struct Player {
    str name;
    int hp = 100;

    fn drop(ref self) { print("drop {self.name}"); }
}

struct Component {
    str name;
    virtual fn kind(view self) : str { "component" }
}

struct Spinner : Component {
    int speed = 0;
    fn kind(view self) : str { "spinner" }
}

fn describe(view Player p) : str { "{p.name} ({p.hp} hp)" }
fn hpOf(view Player p) : int { p.hp }
fn label(view Component c) : str { "{c.name}: {c.kind()}" }
fn make(str name) : Shared<Player> { new Player { name: name } }
fn same<T>(view T a, view T b) : bool { a == b }

fn main() {
    var p = new Player { name: "ann" };
    print(describe(p));
    p.hp = 70;
    print("{describe(p)} {hpOf(p)} refs {p.refCount()}");
    print("{describe(make("tmp"))} then {hpOf(make("tmp2"))}");
    let s = new Spinner { name: "fan", speed: 2 };
    print(label(s));
    let List<Shared<Player>> team = [p, make("bob")];
    var total = 0;
    for m in team { total += hpOf(m); }
    print("team {total}");
    // a generic view T takes the handle itself
    print("handles {same(p, team[0])}");
}
