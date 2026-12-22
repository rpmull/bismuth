// last-use moves of by-value parameters: a function owns its copy, so a
// parameter given away at its last use hands its buffer on; one read
// later, run again by a loop, or held by a slice, a lambda or a defer
// keeps its value
struct Box { List<int> xs; str name; }
enum Shape { Many(List<int> xs), One(int x) }

fn addr(view List<int> xs) : str { unsafe { "{xs.asSlice().data()}" } }
fn wrap(List<int> xs, str name) : Box { Box { xs: xs, name: name } }
fn wrapNew(List<int> xs) : Shared<Box> { new Box { xs: xs, name: "new" } }
fn through(List<int> xs) : Box { wrap(xs, "through") }
fn maybe(List<int> xs, bool some) : List<int>? {
    if !some { return null; }
    let r = keep(xs);
    r
}
fn keep(List<int> xs) : List<int> { xs }
fn result(List<int> xs) : Box ! str {
    if xs.len() == 0 { return "empty"; }
    let b = Box { xs: xs, name: "ok" };
    b
}
fn generic<T>(ref List<T> into, T x) { ref into.push(x); }

fn readLater(List<int> xs) : str { let b = wrap(xs, "a"); "{b.xs} {xs.len()}" }
fn twice(List<int> xs) : str { let p = (xs, xs); "{p.0} {p.1}" }
fn order(List<int> xs, int n) : str { "{xs.len() + n}" }
fn sameStmt(List<int> xs) : str { let b = Box { name: order(xs, 1), xs: xs }; "{b.xs} {b.name}" }
fn looped(List<int> xs, int n) : int {
    var total = 0;
    for i in 0..n { let b = wrap(xs, "l"); total += b.xs.len() + i; }
    total
}
fn whileLoop(List<int> xs) : int {
    var n = 0;
    var t = 0;
    while n < 3 { t += keep(xs).len(); n += 1; }
    t
}
fn sliced(List<int> xs) : str { let s = xs.asSlice(); let b = wrap(xs, "s"); "{s} {b.xs}" }
fn captured(List<int> xs) : str { let f = () => xs.len(); let b = wrap(xs, "c"); "{f()} {b.xs}" }
fn deferred(List<int> xs) : int { defer print("deferred {xs}"); let b = wrap(xs, "d"); b.xs.len() }
fn branches(List<int> xs, bool a) : str {
    if a { let b = wrap(xs, "yes"); return "{b.xs} {b.name}"; }
    let b = wrap(xs, "no");
    "{b.xs} {b.name}"
}
fn reassigned(List<int> xs) : str {
    let a = wrap(xs, "old");
    xs = [7, 8];
    let b = wrap(xs, "new");
    "{a.xs} {b.xs}"
}
fn changed(List<int> xs) : List<int> { ref xs.push(99); let r = keep(xs); r }
fn matched(Shape s) : List<int> { match s { Many(xs) => xs, One(x) => one(x) } }
fn one(int x) : List<int> { [x] }
fn matchedKeep(Shape s) : str { let a = match s { Many(xs) => xs, One(x) => one(x) }; "{a} {s}" }
fn narrowed(List<int>? xs) : int { if xs == null { return -1; } let b = wrap(xs, "n"); b.xs.len() }
fn text(str s) : List<str> { var r = List<str>(); ref r.push(s); r }
fn shadow(List<int> xs) : str { let a = wrap(xs, "o"); { let List<int> xs = [5]; let b = wrap(xs, "i"); return "{a.xs} {b.xs}"; } }
async fn later(List<int> xs) : int { sleep(1.ms); let b = wrap(xs, "t"); b.xs.len() }
fn recurse(List<int> xs, int n) : List<int> { if n == 0 { return xs; } ref xs.push(n); recurse(xs, n - 1) }

struct Sink {
    List<List<int>> all;
    fn put(ref self, List<int> xs) { ref self.all.push(xs); }
    fn both(ref self, List<int> xs) { ref self.all.push(xs); ref self.all.push(xs); }
}

fn main() {
    var List<int> xs = [1, 2, 3];
    let a0 = addr(xs);
    let b = through(xs);
    print("{b} moved {addr(b.xs) == a0}");
    let List<int> ys = [4, 5];
    let a1 = addr(ys);
    let n = wrapNew(ys);
    print("{n.xs} moved {addr(n.xs) == a1}");
    let List<int> zs = [6];
    print("{maybe(zs, true)} {maybe(zs, false)} {zs}");
    print("{result(zs)} {result([])}");
    var into = List<List<int>>();
    generic(ref into, zs);
    print("{into} {zs}");
    print("{readLater(zs)} {twice(zs)} {sameStmt(zs)} {looped(zs, 3)} {whileLoop(zs)}");
    print("{sliced(zs)} {captured(zs)} {deferred(zs)}");
    print("{branches(zs, true)} {branches(zs, false)} {reassigned(zs)} {changed(zs)} {zs}");
    print("{matched(Shape.Many(zs))} {matched(Shape.One(3))} {matchedKeep(Shape.Many(zs))} {narrowed(zs)} {narrowed(null)}");
    print("{text("line {zs.len()}")} {shadow(zs)} {recurse(zs, 4)} {await later(zs)} {await spawn later(zs)}");
    var s = Sink { all: List<List<int>>() };
    ref s.put(zs);
    ref s.both(zs);
    print("{s.all}");
    let f = (List<int> q) => wrap(q, "lambda");
    let g = (List<int> q) => { let r = wrap(q, "block"); r };
    let h = (List<int> q) => { let r = wrap(q, "used"); "{r.xs} {q}" };
    print("{f(zs)} {g(zs)} {h(zs)} {zs}");
    print("{into.map(q => keep(q))} {into}");
}
