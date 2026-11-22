// A defer runs at the end of its scope, so a narrowed variable it uses may
// not be set to a possibly-null value after the defer.
// error: 12:9: error: cannot assign a nullable value to x here: a lambda or defer above reads x as non-null
// error: 22:5: error: cannot assign a nullable value to w here: a lambda or defer above reads w as non-null
struct Node { int v; }
fn maybe(int i) : Shared<Node>? { i == 1 ? null : new Node { v: i } }

fn f(Shared<Node>? w0) {
    var x = maybe(5);
    if x != null {
        defer print("{x.v}");
        x = maybe(1);
    }
    var y = maybe(5);
    if y != null {
        defer print("{y.v}");
        y = new Node { v: 3 };    // still non-null: fine
    }
    var w = w0;
    if w == null { return; }
    defer print("{w.v}");
    w = null;
}

fn main() {
    var z = maybe(4);
    defer {
        if z != null {
            z = maybe(1);         // narrowed inside the defer: fine
        }
    }
    f(maybe(6));
}
