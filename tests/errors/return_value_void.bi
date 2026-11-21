// A function with no return type returns nothing, so `return` with a
// value there is an error (#161). Returning a void call is still fine.
// error: 8:17: error: cannot return a value of type integer literal from a function with no return type
// error: 9:17: error: cannot return a value of type str from a function with no return type
// error: 10:33: error: cannot return a value of type i64 from a function with no return type
fn done() {}
fn ok() { return done(); }
fn f() { return 5; }
fn g() { return "str"; }
fn h(int a) { if a > 0 { return a; } }
fn main() {
    ok();
    f();
    g();
    h(1);
    print("done");
}
