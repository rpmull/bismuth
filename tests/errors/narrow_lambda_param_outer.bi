// error: 11:28: error: s may be null
fn run(fn() f) { f(); }
fn run1(fn(int) f) { f(1); }
fn g(str? x) : str? { x }

// the outer lambda changes s; a nested lambda's parameter named s does
// not hide that
fn a(str? p) : int {
    var s = g(p);
    run(() => { s = null; run1(s => { s = 2; }); });
    if s != null { return s.len; }
    0
}

fn main() { print("{a("x")}"); }
