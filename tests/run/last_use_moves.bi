// last-use moves (#277): a local list or string given away at its last use
// is moved, not copied; one still read later (after, through a slice, a
// lambda or a defer, or in another branch) keeps its value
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
