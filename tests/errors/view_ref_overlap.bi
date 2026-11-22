// A call that passes a place by view and a place holding it by ref: the
// callee can free or move the storage through the ref, then read the view,
// which points into it (#218).
// error: 23:6: error: xs[...] is passed by view and xs by ref to one call
// error: 24:6: error: names[...] is passed by view and names by ref to one call
// error: 25:10: error: s.l[...] is passed by view and s by ref to one call
struct P { int x; int y; int z; int w; int v; }
struct S { List<str> l; }
impl S {
    fn wipe(ref self, view str x) { self.l = List<str>(); print("{x}"); }
}
fn f(view P a, ref List<P> l) {
    l = List<P>();
    for i in 0..1000 { ref l.push(P { x: 9, y: 9, z: 9, w: 9, v: 9 }); }
    print("{a.x}");
}
fn g(view str a, ref List<str> l) { ref l.clear(); print("{a}"); }
fn main() {
    var List<P> xs = [P { x: 1, y: 1, z: 1, w: 1, v: 1 }];
    var List<str> names = ["a string long enough to be on the heap"];
    var s = S { l: ["another string long enough for the heap"] };
    var List<P> ys = [P { x: 2, y: 2, z: 2, w: 2, v: 2 }];
    f(xs[0], ref xs);
    g(names[0], ref names);
    ref s.wipe(s.l[0]);
    // fine: different variables, or copies
    f(ys[0], ref xs);
    let p = xs[0];
    f(p, ref xs);
}
