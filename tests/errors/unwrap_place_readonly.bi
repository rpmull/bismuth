// x! of a nullable place is a place (#774), as writable as x is: not
// through a let binding or a view parameter, not from a parallel for's
// other iterations, and not when x is a value (a call's result, a result
// type, x?.f). A Shared<T>? unwrapped is a handle, and its object's fields
// may be written through a let binding or a view as through any handle
// (#776): w.q!.hp and fixed.q!.hp are accepted.
// error: 25:5: error: cannot assign to w: it is a view parameter
// error: 26:16: error: cannot mutate w: it is a view parameter
// error: 28:18: error: cannot pass by ref w: it is a view parameter
// error: 34:5: error: cannot assign to fixed: it is a let binding (use var)
// error: 37:30: error: parallel for: iterations may only write to their own element; acc is shared
// error: 38:5: error: cannot assign to this expression
// error: 40:5: error: cannot assign to this expression
// error: 41:19: error: cannot call mutating method push on a temporary value
struct P {
    int hp = 1;
    List<int> xs;
}
struct W {
    Shared<P>? q = null;
    P? v = null;
}
fn bump(ref int x) { x += 1; }
fn reads(view W w) {
    w.v!.hp = 2;
    ref w.v!.xs.push(1);
    w.q!.hp = 3;
    bump(ref w.v!.hp);
}
fn make() : P ! str { P { xs: [] } }
fn find() : P? { P { xs: [] } }
fn main() {
    let fixed = W { q: new P { xs: [1] }, v: P { xs: [2] } };
    fixed.v!.hp = 2;
    fixed.q!.hp = 2;
    var acc = W { v: P { xs: [] } };
    parallel for i in 0..4 { acc.v!.hp += i; }
    make()!.hp = 4;
    var r = make();
    r!.hp = 5;
    ref find()!.xs.push(1);
    reads(fixed);
}
