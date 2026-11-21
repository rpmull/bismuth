// error: xs[...] and xs overlap: one call cannot take both by ref
// error: s and s.f overlap
// error: n and n overlap
// error: bag and bag.items[...] overlap
struct S { int f; }
struct Bag { List<int> items; }
fn g(ref int a, ref List<int> b) {
    b = List<int>();
    for i in 0..4 { ref b.push(i); }
    a = 999;
}
fn h(ref S s, ref int f) { s = S { f: 1 }; f = 2; }
fn two(ref int a, ref int b) { a = b; }
impl Bag {
    fn take(ref self, ref int x) {
        self.items = List<int>();
        x = 5;
    }
}
fn main() {
    var List<int> xs = [1, 2, 3];
    g(ref xs[0], ref xs);
    var s = S { f: 0 };
    h(ref s, ref s.f);
    var n = 1;
    two(ref n, ref n);
    var bag = Bag { items: [1] };
    ref bag.take(ref bag.items[0]);
}
