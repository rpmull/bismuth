// a struct extending one from another module: the base's field defaults
// are checked in the base's module, not the subclass's (#355)
import testdata.inherit_base;

struct T : inherit_base.S {
    fn f(view self) : int { self.x }
}

fn main() {
    let s = T {};
    print("{s.x} {s.i.v} {s.f()}");
}
