// A slice of a list that may not be changed (a view parameter, a let
// binding, a field through view self, a loop binding) does not change its
// elements either (#241)
// error: cannot assign to an element of s: it views the elements of xs, and xs is a view parameter
// error: cannot assign to an element of t: it views the elements of xs, and xs is a view parameter
// error: cannot call sortInPlace on a slice of xs: it views the elements of xs, and xs is a view parameter
// error: cannot iterate by ref over s: it views the elements of xs, and xs is a view parameter
// error: cannot call reverseInPlace on a slice of l: it views the elements of l, and l is a let binding
// error: cannot call reverseInPlace on a slice of self.l: it views the elements of self.l, and the method takes `view self`
// error: cannot call reverseInPlace on a slice of e: it views the elements of e, and e is a read-only match or loop binding
struct W { List<int> l; }
impl W {
    fn rev(view self) { self.l.asSlice().reverseInPlace(); }
    fn revOk(ref self) { self.l.asSlice().reverseInPlace(); }
}
fn f(view List<int> xs) {
    var s = xs.asSlice();
    s[1] = 42;
    var t = s.sub(0, 1);
    t[0] += 1;
    xs.sub(0, 3).sortInPlace((a, b) => a < b);
    for x in ref s { x = 1; }
    print("{s[0]} {s.sorted()} {xs.asSlice().sum()}");
}
fn g(ref List<int> xs) {
    var s = xs.asSlice();
    s[1] = 42;
    xs.asSlice().reverseInPlace();
}
fn main() {
    let List<int> l = [3, 2, 1];
    l.asSlice().reverseInPlace();
    var List<int> m = [3, 2, 1];
    m.asSlice().reverseInPlace();
    f(m);
    let List<List<int>> ll = [[1]];
    for e in ll { e.asSlice().reverseInPlace(); }
}
