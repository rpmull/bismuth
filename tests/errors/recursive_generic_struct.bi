// A struct holding itself inline through a generic struct (S holds
// Page<S>?, which holds S?) or through another struct (A holds B, which
// holds A) has no finite size either; the checker recursed until it
// crashed instead of reporting it.
// error: error: struct S contains itself by value through Page<S>; use Shared<S>
// error: error: struct A contains itself by value through B; use Shared<A>
struct Page<T> { T? first; }
struct S { Page<S>? x; }
struct A { int n; B b; }
struct B { A? a; }
fn main() {
    var s = S { x: null };
    print("{s.x == null}");
}
