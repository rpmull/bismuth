// An empty list literal in one arm of ?: takes its type from the other
// arm when nothing else gives one (#365).
fn main() {
    let ok = true;
    var List<int> base = [1];
    let y = ok ? [] : base;
    let z = ok ? base : [];
    let w = !ok ? ([]) : List<str>();
    print("{y} {z} {w.len()}");
}
