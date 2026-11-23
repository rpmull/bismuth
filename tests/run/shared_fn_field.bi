// a field holding a function is called through a Shared handle as on the value
struct Box { fn(int) : int cb; (fn(int) : int)? opt = null; int k = 1; fn twiceK(view self) : int { self.k * 2 } }
fn twice(int x) : int { x * 2 }
fn main() {
    let b = new Box { cb: twice };
    var c = new Box { cb: x => x + 100, k: 7 };
    print("{b.cb(5)} {c.cb(1)} {c.twiceK()}");
    c.cb = twice;
    print("{c.cb(21)}");
    var List<Shared<Box>> bs = [b, c];
    for x in bs { print("{x.cb(x.k)}"); }
}
