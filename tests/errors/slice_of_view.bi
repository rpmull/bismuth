// A MutSlice is taken only from a list that may change: not from a view
// parameter, a let binding, a loop binding, a field through view self or
// an element of a read-only Slice (#241, #263)
// error: cannot take a MutSlice of xs: xs is a view parameter
// error: cannot take a MutSlice of l: l is a let binding
// error: cannot take a MutSlice of self.l: the method takes `view self`
// error: cannot take a MutSlice of e: e is a read-only match or loop binding
// error: cannot take a MutSlice of ls[...]: ls is a read-only Slice
// error: cannot take a MutSlice of ns: ns is a let binding
struct W { List<int> l; }
impl W {
    fn rev(view self) { self.l.asMutSlice().reverseInPlace(); }
    fn revOk(ref self) { self.l.asMutSlice().reverseInPlace(); }
}
fn f(view List<int> xs) {
    let s = xs.asMutSlice();
    print("{s.len()} {xs.asSlice().sum()}");
}
fn byValue(List<int> xs) { xs.asMutSlice().reverseInPlace(); }
fn byRef(ref List<int> xs) { xs.asMutSlice().reverseInPlace(); }
fn elems(Slice<List<int>> ls) { ls[0].asMutSlice().reverseInPlace(); }
fn main() {
    let List<int> l = [3, 2, 1];
    l.asMutSlice().reverseInPlace();
    var List<int> m = [3, 2, 1];
    m.asMutSlice().reverseInPlace();
    f(m);
    let List<List<int>> ll = [[1]];
    for e in ll { e.asMutSlice().reverseInPlace(); }
    var arena = Arena(1.kb);
    let ns = arena.alloc<int>(2);
    ns.asMutSlice().reverseInPlace();
}
