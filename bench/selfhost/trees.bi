// trees.bi in the self-hosted subset: a node owns its children in a List
// (there is no Shared), so each node is two allocations, freed when the
// tree goes out of scope.
struct Node {
    List<Node> kids;
}

fn make(int d) : Node {
    var n = Node { kids: List<Node>() };
    if d > 0 {
        ref n.kids.push(make(d - 1));
        ref n.kids.push(make(d - 1));
    }
    n
}

fn check(view Node n) : int {
    var c = 1;
    for k in n.kids { c += check(k); }
    c
}

fn main() {
    var total = 0;
    for i in 0..40 {
        let t = make(16);
        total += check(t);
    }
    print("{total}");
}
