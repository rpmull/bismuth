// a field named p reads and writes through a Shared handle, whose own
// private field is also p (#326). b, a copy a outlives that is never
// reassigned, does not count (#777): refCount() is 1.
struct At {
    str p;
    int deref = 3;
    int refCount = 4;
}

fn main() {
    var a = new At { p: "x" };
    print(a.p);
    a.p = "y";
    let b = a;
    print("{b.p} {b.deref} {b.refCount} {b.refCount()}");
}
