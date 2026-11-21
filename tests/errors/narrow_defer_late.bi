// A defer that reads a narrowed variable runs after the variable is
// assigned a value that may be null (#155).
// error: 10:9: error: cannot assign a nullable value to x here: a lambda or defer above reads x as non-null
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
}
