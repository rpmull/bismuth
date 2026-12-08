// A by-value Shared<T> parameter that the function only reads (never
// reassigned, passed by ref, read by a lambda, returned, made a block's
// value or given to a builtin such as mem.take) is borrowed (#777): a
// caller passing a local it keeps lends that local's slot, and passes
// anything else as a copy it drops when the call returns. The objects live
// and die as before; only refCount() inside such a function differs.
struct Node {
    str name;
    int v = 0;
    fn drop(ref self) { if self.name != "" { print("drop {self.name}"); } }
    fn clone(view self) : Node { Node { name: self.name, v: self.v } }
}
fn mk(str name, int v) : Shared<Node> { new Node { name: name, v: v } }
fn readV(Shared<Node> n) : int { n.v }
fn counted(Shared<Node> n) : int { n.refCount() }
fn bump(Shared<Node> n) { n.v += 1; }
fn both(Shared<Node> a, Shared<Node> b) : int { a.v + b.v }
fn keep(Shared<Node> n, ref List<Shared<Node>> out) { ref out.push(n); }
fn ret(Shared<Node> n) : Shared<Node> { n }
fn retCopy(Shared<Node> n) : Shared<Node> { let c = n; c }
fn swapped(Shared<Node> n) : int { var m = n; m = mk("swap", 9); m.v + n.v }
fn viaLambda(Shared<Node> n) : int { let f = () => n.v; f() }
fn taken(Shared<Node> n) : str { let m = mem.take(n); m.name }
fn early(Shared<Node> n, int x) : int { n.v + x }
fn fails(bool b) : int ! str { if b { return "no"; } 1 }
fn args(Shared<Node> n, bool b) : int ! str { early(mk("tmp", 1), fails(b)?) + early(n, fails(b)?) }
fn chain(Shared<Node> n) : int { readV(n) + both(n, n) }
fn work(Shared<Node> n) : int { n.v * 2 }
struct Holder {
    Shared<Node> n;
    fn plus(view self, Shared<Node> m) : int { self.n.v + m.v }
}
fn main() {
    let h = mk("h", 1);
    print("read {readV(h)} counted {counted(h)} rc {h.refCount()}");
    bump(h);
    print("bump {h.v} both {both(h, h)} chain {chain(h)}");
    var out = List<Shared<Node>>();
    keep(h, ref out);
    let r = ret(h);
    let r2 = retCopy(h);
    print("kept rc {h.refCount()} {r.v} {r2.v}");
    print("swapped {swapped(h)} lambda {viaLambda(h)} taken {taken(h)} rc {h.refCount()}");
    print("temp {readV(mk("t1", 5))} then");
    print("both temps {both(mk("t2", 1), mk("t3", 2))} then");
    print("args {args(h, false).or(-1)} {args(h, true).isErr()} rc {h.refCount()}");
    let hd = Holder { n: mk("held", 4) };
    print("method {hd.plus(h)} {hd.plus(mk("t4", 6))} rc {h.refCount()}");
    let f = readV;
    print("fn value {f(h)} {f(mk("t5", 7))} rc {h.refCount()}");
    let t = spawn work(h);
    let t2 = spawn work(mk("t6", 3));
    print("tasks {await t} {await t2} rc {h.refCount()}");
    var sum = 0;
    for i in 0..1000 { sum += readV(h) + both(h, h); }
    print("loop {sum} rc {h.refCount()}");
    ref out.clear();
    print("end rc {h.refCount()}");
}
