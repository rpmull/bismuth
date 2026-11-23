// A view into a Shared object next to a copy of the handle is accepted
// when the callee only reads through the handle, changes another field,
// keeps the handle or reassigns its own copy (#443;
// tests/errors/view_handle_overlap.bi has the refused ones).
struct S {
    List<str> l;
    int n = 0;
    fn bump(ref self) { self.n += 1; }
}
fn readOnly(view str v, Shared<S> h) : int { v.len() + h.l.len() }
fn bump(view str v, Shared<S> h) : int {
    h.n += 1;
    ref h.bump();
    v.len()
}
fn keepIt(view str v, Shared<S> h, ref List<Shared<S>> keep) : int {
    ref keep.push(h);
    v.len()
}
fn reassign(view str v, Shared<S> h) : int {
    var g = h;
    g = new S { l: List<str>() };
    v.len() + g.l.len()
}
fn count(Shared<S> h) : int { h.l.len() }
fn main() {
    var h = new S { l: List<str>() };
    ref h.l.push("hello");
    var keep = List<Shared<S>>();
    var n = readOnly(h.l[0], h) + bump(h.l[0], h) + keepIt(h.l[0], h, ref keep) + reassign(h.l[0], h);
    for x in h.l {
        n += count(h) + x.len();
        ref h.bump();
    }
    print("{n} {h.n} {keep.len()}");
}
