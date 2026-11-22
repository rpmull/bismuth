// A Slice<T> is read-only, wherever it comes from (a parameter, a
// returned slice, a struct field); writing takes a MutSlice<T>, which a
// Slice never converts to (#263)
// error: cannot assign to an element of s: Slice<i64> is read-only
// error: cannot assign to an element of t: Slice<i64> is read-only
// error: cannot assign to an element of hd.s: Slice<i64> is read-only
// error: cannot assign to an element of a Slice: Slice<i64> is read-only
// error: cannot iterate by ref over s: Slice<i64> is read-only
// error: cannot pass by ref an element of s: Slice<i64> is read-only
// error: Slice<i64> has no method sortInPlace (it changes the elements: call it on a MutSlice<T>, from asMutSlice())
// error: Slice<i64> has no method reverseInPlace (it changes the elements
// error: type mismatch: expected MutSlice<i64>, got Slice<i64> (a Slice is read-only
// error: type mismatch: expected MutSlice<i64>, got Slice<i64>
// error: cannot take a MutSlice of l: l is a let binding
struct Holder { Slice<int> s; }
fn inc(ref int x) { x += 1; }
fn g(Slice<int> s) {
    s[0] = 1;
    s[1] += 2;
    for x in ref s { x = 0; }
    inc(ref s[0]);
    s.sortInPlace((view int a, view int b) => a < b);
}
fn h(view List<int> xs) : Slice<int> { xs.asSlice() }
fn w(MutSlice<int> s) { s[0] = 1; }
fn back(Slice<int> s) : MutSlice<int> { s }
fn main() {
    let List<int> l = [3, 2, 1];
    var t = h(l);
    t[0] = 9;
    var hd = Holder { s: l.asSlice() };
    hd.s[0] = 9;
    l.asSlice()[0] = 9;
    l.asSlice().reverseInPlace();
    w(l.asSlice());
    w(l.asMutSlice());
    g(l.asSlice());
    print("{back(l.asSlice()).len()}");
}
