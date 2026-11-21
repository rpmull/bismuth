// error: cannot change a inside a for loop over it
// error: cannot change m inside a for loop over it
// error: cannot change s inside a for loop over s.xs
// error: cannot change ll inside a for loop over ll[...]
// error: cannot change s.xs inside a for loop over it
struct S { List<int> xs; }
fn grow(ref List<int> l) { ref l.push(1); }
fn main() {
    var List<int> a = [1, 2, 3];
    for x in a {
        if x < 3 { ref a.push(x * 10); }
        print("x={x}");
    }
    var m = Map<str, int>.new();
    ref m.set("a", 1);
    for k, v in m {
        ref m.remove(k);
    }
    var s = S { xs: [1, 2] };
    for x in s.xs { s = S { xs: [] }; }
    var List<List<int>> ll = [[1], [2]];
    for x in ll[0] { ref ll.push([x]); }
    for x in s.xs { grow(ref s.xs); }
}
