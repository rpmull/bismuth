// A Shared or Weak handle returned by a call given a temporary as a view
// argument points at its own object, not into the temporary (#353)
struct Node { str name; }

fn join(str a, str b) : str { "{a}/{b}" }
fn boot(view str dir) : Shared<Node> { new Node { name: dir } }
fn weakOf(view str dir, view Shared<Node> n) : Weak<Node> { n.weak() }

fn main() {
    var b = boot(join("x", "y"));
    let w = weakOf(join("a", "b"), b);
    b.name = "{b.name}!";
    print("{b.name} {w.get()?.name ?? "gone"}");
}
