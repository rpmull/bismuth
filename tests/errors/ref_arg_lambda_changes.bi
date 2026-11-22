// A call that takes a ref into a variable and a lambda that changes that
// variable: the callee can run the lambda, which frees or moves what the
// ref points into, then write through the ref (#195).
// error: 13:8: error: xs[...] is passed by ref to a call that is also given a lambda that changes xs
// error: 15:8: error: xs[...] is passed by ref to a call that is also given a lambda that changes xs
// error: 16:8: error: h.n.data[...] is passed by ref to a call that is also given a lambda that changes h
struct Inner { List<int> data; }
struct Holder { Inner n; }
fn run(ref int slot, fn() f) { f(); slot = 999; }
fn main() {
    var List<int> xs = [0, 1, 2, 3];
    var h = Shared<Holder>.new(Holder { n: Inner { data: [1] } });
    run(ref xs[0], () => { xs = List<int>(); for i in 0..4 { ref xs.push(100 + i); } });
    let g = () => { ref xs.push(5); };
    run(ref xs[1], g);
    run(ref h.n.data[0], () => { h.n = Inner { data: [] }; });
    // fine: the lambda does not change xs, or the ref is to the whole variable
    run(ref xs[0], () => { print("{xs.len}"); });
    var y = 1;
    run(ref y, () => { y = 3; });
    var List<int> zs = [1];
    run(ref zs[0], () => { ref xs.push(1); });
    print("{xs} {y} {zs}");
}
