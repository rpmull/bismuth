// A struct holding itself inline (also through T? or an array) has no
// finite size; this crashed the checker (stack overflow) for T?.
// error: 5:26: error: struct Node contains itself by value; use Shared<Node> (or Shared<Node>? for an optional link)
// error: 6:22: error: struct Pair contains itself by value
struct Node { int value; Node? next; }
struct Pair { int n; [2]Pair kids; }
fn main() {
    let n = Node { value: 1 };
    print("{n.value}");
}
