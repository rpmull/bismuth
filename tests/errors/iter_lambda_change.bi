// A for loop body cannot call a lambda declared outside the loop that
// changes the collection being iterated, directly or by passing it on
// (#217).
// error: 11:23: error: cannot call grow inside a for loop over xs: it holds a lambda that changes xs, which the change may free
// error: 14:24: error: cannot call again inside a for loop over xs: it holds a lambda that changes xs, which the change may free
// error: 15:23: error: cannot call grow inside a for loop over xs: it holds a lambda that changes xs, which the change may free
fn run(fn() f) { f(); }
fn main() {
    var List<str> xs = ["a", "b", "c"];
    let grow = () => { for i in 0..100 { ref xs.push("string number {i}"); } };
    for x in xs { grow(); print("{x}"); break; }
    let reset = () => { xs = List<str>(); };
    let again = reset;
    for x in xs { again(); print("{x}"); }
    for x in xs { run(grow); print("{x}"); }
}
