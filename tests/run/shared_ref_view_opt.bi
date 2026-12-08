// A Shared<T> place passes as a ref T (the object it points to), and a
// Shared<T>? (or a Shared<T>) as a view T?, null staying null (#775).
struct P {
    int hp = 1;
    List<str> names;
}
struct W {
    Shared<P> h;
    Shared<P>? q = null;
}
fn bump(ref P p) {
    p.hp += 1;
    ref p.names.push("b{p.hp}");
}
fn show(view P? p) : int { p != null ? p.hp * 10 + p.names.len() : -1 }
fn main() {
    var w = W { h: new P { names: [] }, q: new P { names: ["x"] } };
    bump(ref w.h);
    bump(ref w.h);
    let p = new P { names: [] };
    bump(ref p);
    print("{w.h.hp} {w.h.names} {p.hp} {p.names}");
    print("{show(w.q)} {show(w.h)} {show(p)}");
    w.q = null;
    let Shared<P>? none = null;
    print("{show(w.q)} {show(none)}");
    w.q = p;
    bump(ref w.q!);
    print("{show(w.q)} {p.hp}");
}
