// A struct can't extend a non-struct, itself, or a generic struct (a
// generic struct may extend a plain one: tests/run/inherit_generic.bi).
// error: Loop extends itself through Loop
// error: Num can only extend a struct, not i64
// error: generic structs cannot be extended yet
// error: a generic struct cannot have virtual methods yet (run)
struct Loop : Loop { int x; }
struct Num : int { int y; }
struct Box<T> { T value; }
struct IntBox : Box<int> { int extra; }
struct Runner<T> {
    T job;
    virtual fn run(view self) { }
}
fn main() {}
