struct Node {
    Shared<Node>? left;
    Shared<Node>? right;
}

fn make(int d) : Shared<Node> {
    if d == 0 { return new Node { left: null, right: null }; }
    new Node { left: make(d - 1), right: make(d - 1) }
}

fn check(view Shared<Node> n) : int {
    var c = 1;
    if n.left != null { c += check(n.left!); }
    if n.right != null { c += check(n.right!); }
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
