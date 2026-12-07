// A Shared<T> handle in a let binding, or reached through a view, fixes
// the handle, not the object it points to: its fields may be assigned as a
// ref method call could already change them (#776).
struct P {
    int hp = 1;
    List<int> xs;
    fn hit(ref self) { self.hp -= 1; }
}
struct W {
    Shared<P> h;
    Shared<P>? q = null;
}
fn viaView(view W w) {
    ref w.h.hit();
    w.h.hp += 10;
    ref w.h.xs.push(3);
    w.q!.hp += 1;
}
fn main() {
    let p = new P { xs: [] };
    ref p.hit();
    p.hp = 5;
    ref p.xs.push(1);
    p.xs[0] = 2;
    let w = W { h: p, q: new P { xs: [] } };
    viaView(w);
    print("{p.hp} {p.xs} {w.q!.hp}");
}
