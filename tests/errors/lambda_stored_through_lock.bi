// a lambda stored through a lambda's ref parameter (Mutex.lock's callback)
// reaches what the lock holds, which outlives the enclosing function's
// locals (#355)
// error: this lambda captures h by reference and is stored in l, which outlives h; pass h as a parameter of the lambda or keep it in a Shared
struct Box { int n; }
struct Reg { Mutex<List<fn(int)>> fs = Mutex<List<fn(int)>>.new([]); }
fn add(view Reg r, Shared<Box> b) {
    let h = b;
    r.fs.lock(l => { ref l.push(x => print("{x} {h.n}")); });
}
fn main() {
    let r = Reg {};
    add(r, new Box { n: 7 });
    for f in r.fs.get() { f(1); }
}
