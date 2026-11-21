// Loops over a list may write its elements, change other lists and loop
// over a copy of the list they grow.
struct S { List<int> xs; int sum; }

fn main() {
    var List<int> a = [1, 2, 3];
    for i, x in a { a[i] = x * 2; }
    for x in ref a { x += 1; }
    for x in a.clone() {
        if x < 5 { ref a.push(x * 10); }
    }
    print("{a}");
    var s = S { xs: [1, 2, 3], sum: 0 };
    for x in s.xs { s.sum += x; }
    print("{s.sum}");
    var List<List<int>> ll = [[1, 2], [3]];
    for x in ll[0] { ref ll[1].push(x); }
    print("{ll}");
    var m = Map<str, int>.new();
    ref m.set("a", 1);
    ref m.set("b", 2);
    var gone = List<str>();
    for k, v in m {
        if v > 1 { ref gone.push(k); }
    }
    for k in gone { ref m.remove(k); }
    print("{m.len()} {m.has("a")}");
}
