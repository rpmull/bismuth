// Nullable reference-counted values are one word: null is the zero
// pointer. Every nullable operation must behave as with a flag.

struct Node {
    int id;
    Shared<Node>? next;
}

struct Holder {
    Shared<Node>? a;
    Weak<Node>? w;
    int tail;
}

fn chainLen(Shared<Node>? n) : int {
    match n {
        null => 0,
        x => 1 + chainLen(x.next),
    }
}

fn describe(Shared<Node>? n) : str {
    match n {
        null => "none",
        x => "node {x.id}",
    }
}

fn main() {
    var Shared<Node>? empty = null;
    print("empty is null: {empty == null}, len {chainLen(empty)}, {describe(empty)}");
    let c = new Node { id: 3, next: null };
    let b = new Node { id: 2, next: c };
    let a = new Node { id: 1, next: b };
    print("chain {chainLen(a)} first {describe(a)} second {describe(a.next)}");
    print("safe nav: {a.next?.id ?? -1} {c.next?.id ?? -1}");
    print("refcount of c: {c.refCount()}");
    var Shared<Node>? opt = c;
    print("after copy into nullable: {c.refCount()}");
    opt = null;
    print("after clearing it: {c.refCount()}");

    // weak references and upgrade
    let w = c.weak();
    let up = w.get();
    print("upgrade: {up != null} {up!.id}");
    var h = Holder { a: b, w: w, tail: 77 };
    print("holder: {h.a!.id} {h.w != null} {h.tail}");
    h.a = null;
    print("holder cleared: {h.a == null} {h.tail}");

    // nullable Shared in collections
    var List<Shared<Node>?> xs = [a, null, c, null];
    var nulls = 0;
    for x in xs { if x == null { nulls += 1; } }
    print("list: {xs.len} items, {nulls} null");
    let copies = xs.clone();
    print("clone keeps nulls: {copies[1] == null} {copies[2]!.id}");
    print("rc of a with the lists: {a.refCount()}");
}
