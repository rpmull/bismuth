// last-use moves for recursive types (#505): an enum that holds lists of
// itself (a JSON tree) is moved at its last use like any other plain type;
// one still read later keeps its value
enum Node {
    Leaf(int v),
    Items(List<Node>),
    Fields(List<Field>),
}
struct Field { str key; Node value; }

fn count(view Node n) : int {
    match n {
        Leaf(v) => 1,
        Items(xs) => xs.fold(1, (acc, x) => acc + count(x)),
        Fields(fs) => fs.fold(1, (acc, f) => acc + count(f.value)),
    }
}

fn leaves(int n) : Node {
    var xs = List<Node>();
    for i in 0..n { ref xs.push(Node.Leaf(i)); }
    Node.Items(xs)
}

fn wrap(str key, Node v) : Node {
    var fs = List<Field>();
    ref fs.push(Field { key: key, value: v });
    Node.Fields(fs)
}

fn main() {
    var all = List<Node>();
    for i in 0..3 {
        let t = leaves(i + 1);
        let w = wrap("k{i}", t);
        ref all.push(w);
    }
    print("{all.len()} {count(Node.Items(all))}");
    // not moved: read after the pass
    var keep = leaves(2);
    let outer = wrap("keep", keep);
    print("{count(keep)} {count(outer)}");
    var List<Node> held = List<Node>();
    ref held.push(keep);
    print("{count(keep)} {held.len()} {count(held[0])}");
    print("{all[2]}");
}
