// An assignment on the right of && runs after the null check on its
// left, so the body does not see the variable or field as non-null
// (#216).
// error: 10:51: error: x may be null: use ?.v or check it against null first
// error: 12:68: error: operator + is not defined for i64? and i64
struct Node { int v; }
struct S { int? v; }
fn main() {
    var Shared<Node>? x = new Node { v: 7 };
    if x != null && { x = null; true } { print("{x.v}"); }
    var s = S { v: 3 };
    while s.v != null && { s = S { v: null }; true } { print("{s.v + 1}"); }
}
