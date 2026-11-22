// A for loop body that calls a function value read from a field or an
// element, whose lambdas change the loop's collection (#223).
// error: 12:20: error: cannot call h.cb inside a for loop over xs
// error: 15:24: error: cannot call fs[...] inside a for loop over xs
struct H { fn() cb; }
fn main() {
    var List<str> xs = ["a", "b"];
    var List<int> other = [1];
    let h = H { cb: () => { for i in 0..200 { ref xs.push("string number {i}"); } } };
    var List<fn()> fs = List<fn()>();
    ref fs.push(() => { for i in 0..200 { ref xs.push("s {i}"); } });
    for x in xs { h.cb(); print("{x}"); break; }
    let k = H { cb: () => { ref other.push(1); } };
    for x in xs { k.cb(); print("{x}"); }
    for x in xs { fs[0](); print("{x}"); break; }
    print("{other}");
}
