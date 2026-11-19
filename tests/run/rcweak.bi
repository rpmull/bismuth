struct T { int v; }
fn main() {
    var Weak<T>? w = null;
    {
        let a = new T { v: 5 };
        w = a.weak();
        let w2 = a.weak();
        print("alive {w!.get() != null} {w2.get()!.v} rc {a.refCount()}");
    }
    print("after scope: alive {w!.get() != null}");
    w = null;
    // weak outliving strong, strong outliving weak
    let b = new T { v: 9 };
    { let x = b.weak(); let y = x.clone(); print("clones {y.get()!.v}"); }
    print("b still {b.v} rc {b.refCount()}");
}
