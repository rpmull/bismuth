// MutSlice<T>: writing elements through a slice, and its implicit
// conversion to the read-only Slice<T> (#263)

struct Box { MutSlice<int> w; Slice<int> r; }

struct Bag { List<int> l; }

impl Bag {
    fn sortAll(ref self) { self.l.asMutSlice().sortInPlace((a, b) => a < b); }
    fn items(view self) : Slice<int> { self.l.asSlice() }
}

fn fill(MutSlice<int> s, int v) {
    for x in ref s { x = v; }
}

fn total(Slice<int> s) : int { s.sum() }

fn firstOf<T>(Slice<T> s) : T { s[0] }

fn asRead(MutSlice<int> s) : Slice<int> { s }

fn bump(ref List<int> xs) {
    var s = xs.asMutSlice();
    s[0] += 100;
}

fn main() {
    var List<int> xs = [5, 3, 9, 1, 7];
    var s = xs.asMutSlice();
    s[0] = 50;
    s[1] += 1;
    print("{xs} {s.len()} {s}");

    // sub keeps the kind: a MutSlice's sub writes, a Slice's reads
    var mid = s.sub(1, 4);
    mid.reverseInPlace();
    print("{xs}");
    let r = xs.asSlice().sub(0, 2);
    print("{r} {r.sum()}");

    xs.asMutSlice().sortInPlace((a, b) => a < b);
    print("{xs}");

    // a MutSlice converts to a Slice: arguments, generic arguments,
    // returns, assignments and struct fields
    fill(xs.asMutSlice().sub(3, 5), 0);
    print("{xs} {total(xs.asMutSlice())} {firstOf(xs.asMutSlice())}");
    var Slice<int> ro = xs.asSlice();
    ro = xs.asMutSlice();
    print("{asRead(xs.asMutSlice()).len()} {ro.max()}");
    let b = Box { w: xs.asMutSlice(), r: xs.asMutSlice() };
    var w = b.w;
    w[0] = -1;
    print("{b.r[0]} {xs}");

    // Slice methods through a MutSlice
    let m = xs.asMutSlice();
    print("{m.filter(x => x > 0)} {m.contains(9)} {m.sorted()} {m.toList()}");

    // a value parameter, a ref parameter, and ref self may give one
    bump(ref xs);
    var bag = Bag { l: [3, 1, 2] };
    ref bag.sortAll();
    print("{xs[0]} {bag.items()}");

    // the elements of an arena allocation
    var arena = Arena(1.kb);
    var ns = arena.alloc<int>(4);
    for i in 0..ns.len() { ns[i] = 4 - i; }
    ns.asMutSlice().sortInPlace((a, b) => a < b);
    print("{ns}");
}
