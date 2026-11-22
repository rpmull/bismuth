// last-use moves (#277): a local list or string given away at its last use
// is moved, not copied; one still read later (after, through a slice, a
// lambda or a defer, or in another branch) keeps its value. A use only
// moves when it is the one use of its local in that statement and no loop
// runs it again, since evaluation order is not source order (#344, #348)
struct Holder { List<str> items; str name; }
fn build(int n) : Holder {
    var parts = List<str>();
    for i in 0..n { ref parts.push("item {i}"); }
    let nm = "holder {n}";
    var h = Holder { items: List<str>(), name: "" };
    h.items = parts;
    h.name = nm;
    h
}
fn mk(int n) : Holder {
    var parts = List<str>();
    for i in 0..n { ref parts.push("p{i}"); }
    let label = "L{n}";
    Holder { items: parts, name: label }
}
fn main() {
    var all = List<str>();
    for i in 0..5 {
        let s = "line {i}";
        ref all.push(s);
    }
    let h = build(3);
    let h2 = mk(2);
    print("{all} {h.items} {h.name} {h2}");
    // not moved: used after
    var keep = List<int>();
    ref keep.push(1);
    var w = List<List<int>>();
    ref w.push(keep);
    ref keep.push(2);
    print("{w} {keep}");
    // slice keeps it
    var q = List<int>();
    ref q.push(7);
    let sl = q.asSlice();
    var hold = List<List<int>>();
    ref hold.push(q);
    print("{sl} {hold}");
    // lambda captures it
    var c = List<int>();
    ref c.push(9);
    let f = () => c.len();
    var hc = List<List<int>>();
    ref hc.push(c);
    print("{f()} {hc}");
    // defer reads it
    var d = "deferred";
    defer print(d);
    var ds = List<str>();
    ref ds.push(d);
    print("{ds}");
    let cond = all.len() > 2;
    let pick = "picked";
    let other = "other";
    let r = cond ? pick : other;
    print("{r}");
    hooks();
    order();
}

struct S { str a; int n; }
struct T { List<int> xs; int n; str label; }

fn len(str s) : int { s.len() }
fn both(List<int> xs, int n) : str { "{xs.len()} {n}" }
fn pair(int n, List<int> xs) : str { "{n} {xs.len()}" }
fn keepN(List<int> xs, int n) : int { xs.len() + n }

// a struct literal is built in field-declaration order, call arguments
// left to right, and a loop runs a use again: none of these moves early
fn order() {
    let text = "hello 2";
    let s = S { n: len(text), a: text };
    print("{s.a} {s.n}");
    var xs = List<int>();
    ref xs.push(1);
    ref xs.push(2);
    let t = T { label: "{xs.len()}", n: xs.len(), xs: xs };
    print("{t.xs} {t.n} {t.label}");
    var ys = List<int>();
    ref ys.push(5);
    print(both(ys, ys.len()));
    var zs = List<int>();
    ref zs.push(6);
    print(pair(zs.len(), zs));
    var named = List<int>();
    ref named.push(7);
    print("{keepN(n: named.len(), xs: named)}");
    let word = "loop";
    var outs = List<str>();
    for i in 0..3 { ref outs.push(word); }
    var k = 0;
    let w2 = "while";
    while k < 2 {
        ref outs.push(w2);
        k += 1;
    }
    print("{outs}");
    var tail = List<int>();
    ref tail.push(8);
    let cond = tail.len() > 0;
    var got = List<List<int>>();
    if cond && tail.len() == 1 { ref got.push(tail); }
    print("{got}");
    // a while condition runs every round (the phosphorus WebSocket send
    // queue never filled when chunk moved on the first)
    var chunk = List<u8>();
    for i in 0..10 { ref chunk.push(7); }
    var total = 0;
    var sent = 0;
    while queue(chunk, ref total) {
        sent += 1;
        if sent >= 10 { break; }
    }
    print("{sent} {total}");
}

fn queue(List<u8> b, ref int total) : bool {
    total += b.len();
    total < 40
}

struct Noisy {
    int id;

    fn clone(view self) : Noisy {
        print("clone {self.id}");
        Noisy { id: self.id }
    }

    fn drop(ref self) { print("drop {self.id}"); }
}

// a type with its own clone and drop is copied as written
fn hooks() {
    let n = Noisy { id: 1 };
    var List<Noisy> ns = [];
    ref ns.push(n);
    print("pushed {ns.len()}");
}
