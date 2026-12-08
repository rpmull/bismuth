// A copy of a handle local or parameter that the source outlives, with
// neither ever reassigned, passed by ref or read by a lambda, is lowered as
// the source's own slot (#777): no count up and down. What it does is
// unchanged: copies taken from it count, as reassigned copies do.
struct P {
    str name;
    int hp = 0;
}
fn rename(Shared<P> handle, str n) : Shared<P> {
    var bs = handle;
    bs.name = n;
    bs
}
fn sum(view List<Shared<P>> ps) : int {
    var t = 0;
    for p in ps {
        let q = p;
        t += q.hp;
    }
    t
}
fn keep(Shared<P> h, ref List<Shared<P>> out) {
    let c = h;
    let d = c;
    ref out.push(d);
    c.hp += 1;
}
fn reassigned(Shared<P> h) : int {
    var c = h;
    c = new P { name: "other" };
    c.hp
}
fn main() {
    let a = new P { name: "a long enough name for the heap" };
    let b = rename(a, "renamed to something long enough");
    var out = List<Shared<P>>();
    keep(a, ref out);
    keep(b, ref out);
    print("{a.name} {b.name} {a.refCount()} {out.len()} {sum(out)} {reassigned(a)} {a.hp}");
    let f = () => { let z = a; z.hp };
    print("{f()}");
}
