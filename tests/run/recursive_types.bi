// Types and default arguments that refer to themselves through an
// indirection (Shared, List) or that end somewhere are fine; the endless
// ones are errors (tests/errors/recursive_decls.bi, #159).
type Link = Shared<Node>?;
struct Node { int v; Link next; }
type A = B;
type B = int;
enum Tree { Leaf(int v), Branch(List<Tree> kids) }
enum E { Cons(int v, Shared<T> rest), Nil }
type T = E;
fn g(int a = h()) : int { a }
fn h(int b = g(5)) : int { b + 1 }

fn sum(view Tree t) : int {
    match t {
        Tree.Leaf(v) => v,
        Tree.Branch(kids) => {
            var s = 0;
            for k in kids { s += sum(k); }
            s
        },
    }
}

fn main() {
    let n = Node { v: 1, next: Shared<Node>.new(Node { v: 2 }) };
    let x = A(3);
    var kids = List<Tree>();
    ref kids.push(Tree.Leaf(4));
    ref kids.push(Tree.Branch(List<Tree>()));
    ref kids.push(Tree.Leaf(5));
    let t = Tree.Branch(kids);
    let e = E.Cons(1, Shared<E>.new(E.Nil));
    print("{n.v} {x} {sum(t)} {g()} {h()} {e}");
}
