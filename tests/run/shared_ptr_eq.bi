// Shared<T>.ptrEq and Weak<T>.ptrEq: two handles to the same object, not
// equal contents; == on handles of one type agrees.
struct Point {
    int x;
    int y;
}

struct Component {
    str name;
    virtual fn kind(view self) : str { "component" }
}

struct Spinner : Component {
    int speed = 0;
    fn kind(view self) : str { "spinner" }
}

fn main() {
    let a = new Point { x: 1, y: 2 };
    let b = new Point { x: 1, y: 2 };
    let c = a;
    print("a~b {a.ptrEq(b)} a~c {a.ptrEq(c)} a==b {a == b} a==c {a == c} contents {a.x == b.x && a.y == b.y}");
    let wa = a.weak();
    print("weak {wa.ptrEq(c.weak())} {wa.ptrEq(b.weak())} {wa.get()?.ptrEq(a) ?? false}");
    let s = new Spinner { name: "fan", speed: 3 };
    let Shared<Component> base = s;
    let other = new Spinner { name: "fan", speed: 3 };
    print("through the base {base.ptrEq(s)} {base.ptrEq(other)} {base.kind()}");
    var List<Shared<Point>> ps = [a, b];
    print("index of c {ps.indexOf(c) ?? -1}, of b {ps.indexOf(b) ?? -1}, found {ps.find(p => p.ptrEq(b)) != null}");
}
