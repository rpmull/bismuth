// A lambda's parameter, or an enclosing lambda's, that shares a later
// local's name changes only the lambda's own copy, so the local still
// narrows after its null check (#259).
struct S {
    int v = 0;
    fn hi(view self) : int { self.v }
}

fn run1(fn(int) f) { f(1); }

fn get(Weak<S> w) : int {
    let m = Mutex<int>.new(0);
    m.lock(s => { s = 1; });
    let s = w.get();
    if s != null { return s.hi(); }
    0
}

fn g(str? x) : str? { x }

fn nested(str? p) : int {
    run1(s => { run1(t => { s = t; }); });
    let s = g(p);
    if s != null { return s.len; }
    0
}

fn main() {
    let a = Shared<S>.new(S { v: 3 });
    print("{get(a.weak())}");
    print("{nested("xy")} {nested(null)}");
}
