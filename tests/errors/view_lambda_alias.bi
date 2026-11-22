// A view or ref into a variable, passed with a lambda that changes the
// variable, or to a function value holding such a lambda: the lambda can
// free or move what the view or ref points into before it is used (#232).
// error: 15:6: error: xs[...] is passed by view to a call that is also given a lambda that changes xs
// error: 16:6: error: names[...] is passed by view to g, which holds a lambda that changes names
// error: 17:6: error: names[...] is passed by ref to h, which holds a lambda that changes names
struct P { int x; int y; int z; int w; int v; }
fn f(view P a, fn() g) { g(); print("{a.x}"); }
fn main() {
    var List<P> xs = [P { x: 1, y: 1, z: 1, w: 1, v: 1 }];
    var List<str> names = ["a string long enough to be on the heap", "b"];
    var List<str> other = ["c"];
    let g = (view str s) => { ref names.clear(); print("{s}"); };
    let h = (ref str s) => { ref names.clear(); s = "z"; };
    f(xs[0], () => { xs = List<P>(); });
    g(names[0]);
    h(ref names[0]);
    // fine: the lambda changes something else, or a copy is passed
    g(other[0]);
    let p = xs[0];
    f(p, () => { xs = List<P>(); });
    print("{other}");
}
