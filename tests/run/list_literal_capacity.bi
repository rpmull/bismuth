// A non-empty List literal allocates room for exactly its elements (#367),
// and grows as usual from there.
struct P { List<int> xs; }

fn takes(List<str> s) : int { s.capacity() }

fn main() {
    let k = 5;
    let List<int> two = [k, k + 1];
    let p = P { xs: [1, 2, 3] };
    var List<int> five = [1, 2, 3, 4, 5];
    let List<int> none = [];
    print("{two.capacity()} {p.xs.capacity()} {five.capacity()} {none.capacity()} {takes(["a"])}");
    ref five.push(6);
    print("{five} {five.capacity()}");
}
