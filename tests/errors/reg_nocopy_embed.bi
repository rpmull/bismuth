struct Handle {
    int fd;
    fn drop(ref self) {}
}

struct Holder {
    Handle h;
}

enum Wrap {
    Case(Handle),
    Empty,
}

fn takeH(Holder a) {}
fn takeW(Wrap w) {}

fn main() {
    var a = Holder { h: Handle { fd: 1 } };
    let b = a; // error: 20:13: error: cannot copy a value of type Handle
    var w = Wrap.Case(Handle { fd: 2 });
    let w2 = w; // error: 22:14: error: cannot copy a value of type Handle
    takeH(b);
    takeW(w2);
    takeH(a);
    takeW(w);
}
