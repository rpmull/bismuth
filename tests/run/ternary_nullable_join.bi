// a conditional (and if, match) whose later branch is the nullable of
// the first's type is that nullable (#342)
fn maybe(bool b) : str? { b ? "x" : null }

fn pick(int n) : str? {
    match n {
        0 => "zero",
        1 => maybe(true),
        _ => maybe(false),
    }
}

fn main() {
    let s = true ? "a" : maybe(false);
    let t = false ? "a" : maybe(false);
    let u = if false { "b" } else { maybe(true) };
    let v = maybe(false) ?? (true ? maybe(true) : null) ?? "-";
    print("{s ?? "-"} {t == null} {u ?? "-"} {v}");
    print("{pick(0) ?? "-"} {pick(1) ?? "-"} {pick(2) ?? "-"}");
}
