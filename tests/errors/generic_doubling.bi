// A generic whose type argument doubles each step grows its names and
// layout exponentially long before it nests 64 levels deep; bic hung on
// these (#198). A type argument may be made of at most 4096 types.
// error: 9:28: error: generic fn p is instantiated with a type argument made of over 4096 types: does it call itself with a type argument that grows each step (like p<(T, T)> in p<T>)?
// error: 10:8: error: generic struct Node is instantiated with a type argument made of over 4096 types
// error: 2 error(s)
struct Pair<T> { T a; T b; }
fn q<T>(view T x) : int { 0 }
fn p<T>(view T x) : int { p((x, x)) }
struct Node<T> { T v; List<Node<(T, T)>> kids; }
fn main() {
    let n = Node<int> { v: 1, kids: [] };
    // fine: big, but not growing
    let w = Pair<Pair<Pair<Pair<int>>>> { a: Pair<Pair<Pair<int>>> { a: Pair<Pair<int>> { a: Pair<int> { a: 1, b: 2 }, b: Pair<int> { a: 3, b: 4 } }, b: Pair<Pair<int>> { a: Pair<int> { a: 5, b: 6 }, b: Pair<int> { a: 7, b: 8 } } }, b: Pair<Pair<Pair<int>>> { a: Pair<Pair<int>> { a: Pair<int> { a: 1, b: 2 }, b: Pair<int> { a: 3, b: 4 } }, b: Pair<Pair<int>> { a: Pair<int> { a: 5, b: 6 }, b: Pair<int> { a: 7, b: 8 } } } };
    print("{n.v} {p(1)} {q(w)}");
}
