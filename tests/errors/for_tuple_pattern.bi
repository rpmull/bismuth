// for loops unpack tuples; ref iteration over a tuple pattern is refused,
// and a pattern needs two names and a tuple element
// error: for ref cannot unpack a tuple; bind the element and unpack it in the body
// error: a tuple pattern needs at least two names
fn main() {
    var List<(str, int)> pairs = [("a", 1)];
    for (k, v) in ref pairs { print("{k}"); }
    for (k) in pairs { print("{k}"); }
}
