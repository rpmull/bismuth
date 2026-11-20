// x?.f is a value (null when x is), not a place: assigning through it is
// refused. It used to compile, and crash when x was null.
// error: cannot assign through ?.: check t against null first (if t != null { t.next = ... })
// error: cannot assign through ?.: check t against null first (if t != null { t.b = ... })
struct Node { u8 b; Shared<Node>? next = null; }
fn main() {
    var Shared<Node>? t = null;
    t?.next = new Node { b: 1 };
    t?.b += 1;
}
