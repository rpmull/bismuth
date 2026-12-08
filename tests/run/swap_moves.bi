// swap moves both values (#809): a list of a type with its own clone hook,
// or of structs holding a Shared handle, is not cloned element by element
struct Noisy {
    int id;

    fn clone(view self) : Noisy {
        print("clone {self.id}");
        Noisy { id: self.id }
    }

    fn drop(ref self) { print("drop {self.id}"); }
}

struct Node { int v = 0; }
struct Holder { u64 key = 0; Shared<Node>? node = null; }

fn main() {
    var List<Noisy> a = [];
    ref a.push(Noisy { id: 1 });
    ref a.push(Noisy { id: 2 });
    var List<Noisy> b = [];
    print("swap");
    swap(ref a, ref b);
    swap(ref a, ref b);
    swap(ref a, ref b);
    print("swapped {a.len()} {b.len()}");

    let n = new Node { v: 7 };
    var hs = List<Holder>();
    for i in 0..3 { ref hs.push(Holder { key: u64(i), node: n }); }
    var other = List<Holder>();
    swap(ref hs, ref other);
    print("{hs.len()} {other.len()} {other[2].key} {other[0].node?.v ?? 0} {n.refCount()}");

    var x = Noisy { id: 3 };
    var y = Noisy { id: 4 };
    swap(ref x, ref y);
    print("x {x.id} y {y.id}");
    print("end");
}
