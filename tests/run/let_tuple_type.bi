// let and var take a tuple type before the name, as fields and results do;
// a parenthesised list of names still unpacks a tuple
fn pair() : (int, str) { (1, "a") }

fn main() {
    var (int, str) t = pair();
    let (int, str) u = (2, "b");
    let (a, b) = t;
    var (x, y) = u;
    x += 1;
    var (int, str?) w;
    let ((int, int), str) n = ((1, 2), "z");
    t = (5, "e");
    print("{t} {u} {a} {b} {x} {y} {w} {n}");
}
