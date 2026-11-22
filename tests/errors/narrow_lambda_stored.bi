// A lambda that reads a variable narrowed to non-null, stored in a
// variable that outlives the null check: the variable may be set to null
// after the check's scope ends, and the lambda would read the null (#226).
// error: 15:9: error: this lambda uses y as non-null and is stored in g, which outlives the null check of y
struct Node { int v; }
fn maybe(int i) : Shared<Node>? { i == 1 ? null : new Node { v: i } }

fn main() {
    var y = maybe(5);
    var fn() : int g = () => 0;
    var fn() : int ok = () => 0;
    var w = maybe(2);
    let q = 4;
    if y != null {
        g = () => y.v;
        // fine: checks for null itself, or reads no narrowed variable
        ok = () => w?.v ?? q;
        let h = () => y.v;
        print("{h()}");
    }
    y = maybe(1);
    print("{g()} {ok()}");
}
