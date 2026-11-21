// A variant or field declared twice is reported at the duplicate (#166),
// not later as a non-exhaustive match or a missing field in a literal:
// the duplicates are dropped, so nothing else is reported.
// error: 4 error(s)
// error: 9:16: error: duplicate variant A in enum E (first declared at
// error: 10:18: error: duplicate variant A in enum Unused (first declared at
// error: 11:19: error: duplicate field x in struct S (first declared at
// error: 12:29: error: duplicate field v in struct Box (first declared at
enum E { A, B, A }
enum Unused { A, A }
struct S { int x; int x; }
struct Box<T> { T v; int n; T v; }

fn main() {
    let e = E.B;
    match e {
        E.A => print("a"),
        E.B => print("b"),
    }
    let s = S { x: 1 };
    let b = Box<int> { v: 1, n: 2 };
    print("{s.x} {b.v}");
}
