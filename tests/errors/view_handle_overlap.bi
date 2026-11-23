// A view into a Shared object passed to a call that also gets a copy of
// the handle, or a loop over a list in the object whose body passes the
// handle on: through the handle the callee can free what the view or the
// loop reads (#443). Callees that only read, or change other fields, are
// fine (tests/run/view_handle_ok.bi).
// error: 24:14: error: h.l[...] is passed by view and h by value to one call, and f can change h.l
// error: 25:17: error: h.l[...] is passed by view and h by value to one call, and viaWipe can change h.l
// error: 27:13: error: cannot pass h inside a for loop over h.l, and wipe can change h.l
// error: 31:14: error: cannot pass h inside a for loop over h.l, and reset can change h.l
struct S {
    List<str> l;
    fn reset(ref self) { self.l = List<str>(); }
}
fn f(view str v, Shared<S> h) : int {
    h.l = List<str>();
    ref h.l.push("...");
    v.len()
}
fn wipe(Shared<S> h) { h.l = List<str>(); }
fn viaWipe(view str v, Shared<S> h) : int { wipe(h); v.len() }
fn main() {
    var h = new S { l: List<str>() };
    ref h.l.push("a string long enough to be on the heap");
    var n = f(h.l[0], h);
    n += viaWipe(h.l[0], h);
    for x in h.l {
        wipe(h);
        n += x.len();
    }
    for x in h.l {
        ref h.reset();
        n += x.len();
    }
    print("{n}");
}
