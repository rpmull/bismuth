// A lambda that reads a narrowed variable can be called after the variable
// is assigned a value that may be null (#154).
// error: 11:9: error: cannot assign a nullable value to x here: a lambda or defer above reads x as non-null
struct V { int v; }
fn maybe(int i) : V? { if i > 5 { V { v: i } } else { null } }
fn main() {
    var x = maybe(9);
    if x != null {
        let f = () => x.v;
        print("{f()}");
        x = maybe(1);
        print("{f()}");
    }
    // fine: no lambda reads x in the checked region
    if x != null {
        print("{x.v}");
        x = maybe(1);
    }
}
