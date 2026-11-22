// drop and clone run exactly once per live value, even one whose bytes are
// all zero: moving a value out zeroes it, but a hidden live byte (or the
// vtable pointer) tells a moved-out value from a zero one (#192).

struct Slot {
    int index;

    fn clone(view self) : Slot {
        print("clone {self.index}");
        Slot { index: self.index }
    }

    fn drop(ref self) { print("release slot {self.index}"); }
}

struct R {
    int id;
}

// hooks written in an impl rather than the struct body
impl R {
    fn drop(ref self) { print("drop R {self.id}"); }
}

enum Holder {
    Empty,
    One(R r),
}

// a struct with hooks and one extending it that adds none
struct Base {
    int a;
    fn drop(ref self) { print("drop Base {self.a}"); }
}

struct Derived : Base {
    int b;
}

// virtual methods, padding after a field (the vtable pointer marks it live)
struct Component {
    int entity;
    virtual fn name(view self) : str { "component" }
    fn drop(ref self) { print("drop Component {self.entity}"); }
}

struct Spinner : Component {
    f32 angle = 0.0;
    str label = "s";
    fn name(view self) : str { "spinner" }
    fn drop(ref self) { print("drop Spinner {self.label} {self.entity}"); }
}

struct Outer {
    Slot s;
    int n;
}

fn consume(R r) { print("consume {r.id}"); }

fn main() {
    print("-- locals");
    {
        let a = Slot { index: 0 };
        let b = a;
        let c = Slot { index: 1 };
        let d = c;
    }
    print("-- moves");
    {
        var a = Slot { index: 0 };
        let b = mem.take(a);
        print("taken {b.index}");
        var r = R { id: 0 };
        consume(mem.take(r));
    }
    print("-- list");
    {
        var l = List<R>();
        ref l.push(R { id: 0 });
        ref l.push(R { id: 1 });
        let x = ref l.pop();
        print("popped {x?.id ?? -1}");
    }
    print("-- list of clones");
    {
        var l = List<Slot>();
        ref l.push(Slot { index: 0 });
        let m = l;
        print("lens {l.len()} {m.len()}");
    }
    print("-- enum payload");
    {
        let h = Holder.One(R { id: 0 });
        let e = Holder.Empty;
        match h {
            One(r) => print("matched {r.id}"),
            Empty => print("empty"),
        }
    }
    print("-- field");
    {
        let o = Outer { s: Slot { index: 0 }, n: 0 };
        let p = o;
    }
    print("-- inheritance");
    {
        let d = Derived { a: 0, b: 0 };
        let b = Base { a: 0 };
    }
    print("-- virtual");
    {
        let s = Spinner { entity: 0 };
        let c = Component { entity: 0 };
        print("{s.name()} {c.name()}");
    }
    print("-- encode");
    {
        var b = StrBuf.new();
        core.encode(Slot { index: 0 }, ref b);
        var pos = 0;
        let back = core.decode<Slot>(b.rawData(), b.len, ref pos).expect("slot");
        print("decoded {back.index}");
    }
    print("-- end");
}
