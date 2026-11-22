// A char's debug form (with ?, in a list or a struct) is its literal, escaped.
struct S { char c; }
fn main() {
    let List<char> cs = ['a', '\n', '\'', '\\', 'é'];
    print("{cs} {'\n':?} {'x':?} [{'x'}] [{'x':>3}] {S { c: '\t' }}");
}
