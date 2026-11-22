// error: s is a slice of a, which was changed after it was taken
// error: cannot return a slice of xs, which is freed when the function returns
// error: cannot return a slice of ys, which is freed when the function returns
// error: cannot change b in a loop that uses t, a slice of b
// error: u is a slice of st.items, which was changed after it was taken
struct Holder { List<int> items; }
fn mk() : Slice<int> {
    var xs = List<int>();
    for i in 0..4 { ref xs.push(i * 11); }
    xs.asSlice()
}
fn mk2() : Slice<int> {
    var List<int> ys = [1, 2, 3];
    let s = ys.sub(0, 2);
    return s;
}
fn fine(view List<int> xs) : Slice<int> { xs.asSlice() }
fn main() {
    var List<int> a = [1, 2, 3];
    let s = a.sub(0, 3);
    for i in 0..100 { ref a.push(i); }
    print("{s}");
    var List<int> b = [1, 2];
    let t = b.asSlice();
    for i in 0..3 {
        print("{t.len()}");
        ref b.push(i);
    }
    var st = Holder { items: [1] };
    let u = st.items.asSlice();
    ref st.items.push(2);
    print("{u}");
    // taken again after the change: fine
    var v = a.asSlice();
    ref a.push(1);
    v = a.asSlice();
    print("{v.len()} {fine(a).len()} {mk().len()} {mk2().len()}");
}
