// Lambdas kept where the locals they capture still live, or capturing
// nothing, are accepted (#105, #122).
struct Router {
    List<fn(int) : int> hs;
    fn add(ref self, fn(int) : int h) { ref self.hs.push(h); }
}

fn main() {
    let k = 4;
    var fs = List<fn() : int>();
    ref fs.push(() => k);
    print("{fs[0]()}");
    for i in 0..2 {
        var inner = List<fn() : int>();
        ref inner.push(() => i);
        print("{inner[0]()}");
    }
    var r = Router { hs: List<fn(int) : int>() };
    for i in 1..3 { ref r.add(x => x * 2); }
    print("{r.hs[1](5)}");
    var List<int> xs = [3, 1, 2];
    for d in 0..1 { ref xs.sortByInPlace((a, b) => a + d < b + d); }
    print("{xs}");
}
