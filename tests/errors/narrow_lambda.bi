// A lambda made while a variable is narrowed captures it by reference and
// uses it as non-null, so the variable may not be set to a possibly-null
// value while the lambda can still run, nor the lambda stored where it
// outlives the null check.
// error: 15:9: error: cannot assign a nullable value to x here: a lambda or defer above reads x as non-null
// error: 21:9: error: this lambda uses y as non-null and is stored in g, which outlives the null check of y
struct Node { int v; }
fn maybe(int i) : Shared<Node>? { i == 1 ? null : new Node { v: i } }

fn main() {
    var x = maybe(5);
    if x != null {
        let f = () => x.v;
        print("{f()}");
        x = maybe(1);
        print("{f()}");
    }
    var y = maybe(5);
    var fn() : int g = () => 0;
    if y != null {
        g = () => y.v;
    }
    y = maybe(1);
    print("{g()}");
    var z = maybe(3);
    if z != null {
        let h = () => z.v;
        z = new Node { v: 4 };
        print("{h()}");
    }
}
