// Declarations that refer to themselves without end crashed the checker
// with a stack overflow (#159): an enum holding itself by value, a cycle
// of type aliases, a default argument that needs itself again. Shared,
// List and aliases that end somewhere (below them) stay fine.
// error: 13:6: error: enum E contains itself by value; use Shared<E> (or Shared<E>? for an optional link)
// error: 14:6: error: enum Opt contains itself by value; use Shared<Opt>
// error: 15:6: error: enum F contains itself by value through G
// error: 16:6: error: enum G contains itself by value through F
// error: 17:6: error: type T is defined in terms of itself
// error: 19:15: error: default value of parameter a depends on itself
// error: 20:26: error: default value of parameter b depends on itself
// error: 7 error(s)
enum E { A(E e), B }
enum Opt { Some(int n, Opt? next), None }
enum F { C(G g), D }
enum G { H(F f), I }
type T = U;
type U = T;
fn f(int a = f()) : int { a }
fn g(int a = 1, int b = g(2)) : int { a + b }
enum Ok { Cons(int v, Shared<Ok> rest), List(List<Ok> kids), Nil }
type Link = Shared<Node>?;
struct Node { int v; Link next; }

fn main() {
    let e = E.A(E.B);
    let o = Opt.None;
    let c = F.D;
    print("{e} {o} {c} {f()} {g()} {Ok.Nil}");
    let n = Node { v: 1 };
    print("{n.v}");
}
