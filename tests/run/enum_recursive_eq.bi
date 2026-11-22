// == and != on enums and structs that hold themselves (#248)

import std.encoding.json;

enum E { A, N(int n), L(List<E> xs) }

// mutually recursive
enum Tree { Leaf(int v), Node(Forest f) }
struct Forest { List<Tree> trees; str name; }

struct Dir { str name; List<Dir> subs; }

fn main() {
    let v = E.L([]);
    print("{v == E.A} {v != E.A} {v == E.L([])}");
    let w = E.L([E.N(1), E.L([E.A])]);
    print("{w == E.L([E.N(1), E.L([E.A])])} {w == E.L([E.N(1), E.L([E.N(2)])])}");

    let t = Tree.Node(Forest { trees: [Tree.Leaf(1)], name: "a" });
    print("{t == Tree.Node(Forest { trees: [Tree.Leaf(1)], name: "a" })} {t == Tree.Leaf(1)}");

    let d = Dir { name: "r", subs: [Dir { name: "s", subs: [] }] };
    print("{d == Dir { name: "r", subs: [Dir { name: "s", subs: [] }] }} {d != Dir { name: "r", subs: [] }}");

    let j = json.parse("[1, null]").unwrap();
    print("{j != json.Value.Null} {j == json.Value.Null}");
}
