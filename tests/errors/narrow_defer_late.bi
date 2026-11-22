// A defer that reads a narrowed variable runs after the variable is
// assigned a value that may be null (#155).
// error: 11:9: error: cannot assign a nullable value to x here: a lambda or defer above reads x as non-null
// error: 32:13: error: cannot assign a nullable value to y here: a lambda or defer above reads y as non-null
struct V { int v; }
fn maybe(int i) : V? { if i > 5 { V { v: i } } else { null } }
fn main() {
    var x = maybe(9);
    if x != null {
        defer print("{x.v}");
        x = maybe(1);
    }
    // fine: the defer copies what it needs first
    if x != null {
        let v = x.v;
        defer print("{v}");
        x = maybe(1);
    }
    // fine: narrowed inside the defer itself, which runs its body in order
    var z = maybe(8);
    defer {
        if z != null {
            print("{z.v}");
            z = maybe(1);
        }
    }
    // a defer inside the defer still runs after the assignment
    var y = maybe(7);
    defer {
        if y != null {
            defer print("{y.v}");
            y = maybe(1);
        }
    }
}
