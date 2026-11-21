// One call may take disjoint places by ref: different variables,
// different fields of one struct, elements at different literal indexes.
struct P { int x; int y; List<int> log; }

impl P {
    fn note(ref self, ref List<int> other) { ref other.push(self.x); }
}

fn main() {
    var a = 1;
    var b = 2;
    swap(ref a, ref b);
    var p = P { x: 3, y: 4, log: [] };
    swap(ref p.x, ref p.y);
    var List<int> xs = [5, 6];
    swap(ref xs[0], ref xs[1]);
    var other = List<int>();
    ref p.note(ref other);
    print("{a} {b} {p.x} {p.y} {xs} {other}");
}
