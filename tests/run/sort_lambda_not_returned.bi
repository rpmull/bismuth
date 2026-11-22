// a lambda handed to a mutating method whose receiver can't hold it (a
// sort's comparison) is only called, so returning the receiver is fine (#355)
fn order(view List<str> last, List<str> names) : List<str> {
    var ps = names;
    ref ps.sortByInPlace((a, b) => last.contains(a) && !last.contains(b));
    ps
}

fn main() {
    let List<str> l = ["b"];
    let List<str> n = ["a", "b", "c"];
    print("{order(l, n)}");
}
