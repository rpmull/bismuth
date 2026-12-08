// A view into an object behind a Shared handle, given to a call or looped
// over where a change through another handle to the same object could
// free it, reads a copy (#785): the call and the loop see the value from
// before the change, and nothing reads freed memory.
struct P {
    List<str> items;
    int hp = 0;
    fn bump(ref self) { self.hp += 1; }
}
struct W {
    Shared<P> h;
    Shared<P> q;
}
fn g(view str x, ref W w) : int {
    w.h.items = List<str>();
    var keep = List<str>();
    for k in 0..64 { ref keep.push("filler string number {k} that is long enough"); }
    x.len() + keep.len()
}
fn grow(ref W w) {
    for k in 0..40 { ref w.h.items.push("grown {k}, long enough to be on the heap"); }
}
fn deep(view str x, ref W w) : int {
    grow(ref w);
    x.len()
}
fn whole(view P p, ref W w) : int {
    w.h.items = [];
    p.items.len()
}
fn main() {
    let p = new P { items: ["a string long enough to live on the heap"] };
    var w = W { h: p, q: p };
    print("{g(w.q.items[0], ref w)}");
    ref w.h.items.push("again a string long enough to live on the heap");
    print("{deep(w.q.items[0], ref w)}");
    // a view of the whole object reads it in place: the handle keeps it
    print("{whole(w.q, ref w)}");
    ref w.h.items.push("a third string, long enough to be on the heap");
    var n = 0;
    for s in w.q.items {
        for k in 0..40 { ref w.h.items.push("loop {k} pushes a long enough heap string"); }
        n += s.len();
    }
    print("{n} {w.q.items.len()}");
    // a ref method that changes nothing the loop holds needs no copy
    for s in w.q.items { ref w.h.bump(); }
    print("{w.q.hp}");
}
