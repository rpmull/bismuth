// (fn(int) : int)? is a nullable fn value (the parentheses group the fn
// type): it compares with null, narrows and is called. Comparing it with
// null was an error ("fn(i64) : i64? values cannot be compared with ==").
fn dbl(int x) : int { x * 2 }

struct Hook {
    (fn(int) : int)? f;
}

fn pick(bool b) : (fn(int) : int)? {
    if b { return dbl; }
    null
}

fn apply((fn(int) : int)? f, int x) : int {
    if f == null { return -1; }
    f(x)
}

fn main() {
    var h = Hook { f: null };
    print("{h.f == null}");
    h.f = dbl;
    let hf = h.f;
    if hf != null { print("{hf(21)}"); }
    if h.f != null { print("{h.f(8)}"); }
    let g = pick(true);
    if g != null { print("{g(5)}"); }
    print("{pick(false) == null}");
    print("{apply(pick(true), 4)} {apply(null, 4)}");
    var loc = pick(false);
    var (fn(int) : int)? typed = null;
    print("{loc == null} {typed == null}");
    loc = dbl;
    if loc != null { print("{loc(50)}"); }
}
