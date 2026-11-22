// == on a type that holds itself is checked without looping (#248)
// error: F values cannot be compared with ==
// error: Node values cannot be compared with ==
enum F { A, L(List<F> xs), C(fn() : int f) }
struct Node { List<Node> kids; fn() : int f; }
fn main() {
    let v = F.L([]);
    print("{v == F.A}");
    let n = Node { kids: [], f: () => 1 };
    print("{n != n}");
}
