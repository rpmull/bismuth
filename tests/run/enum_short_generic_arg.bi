// .Ok(v), .Err(e) and .Variant(fields) as arguments of generic methods:
// the enum comes from the parameter's type once the receiver gives T.
enum Shape { Dot, Circle(f32 r) }

struct Box<T> {
    List<T> items;

    fn add(ref self, T x) { ref self.items.push(x); }
}

fn main() {
    var rs = List<int ! str>();
    ref rs.push(.Ok(1));
    ref rs.push(.Err("bad"));
    ref rs.insert(0, .Ok(2));
    var b = Box<int ! str> { items: List<int ! str>() };
    ref b.add(.Ok(3));
    var rm = Map<str, int ! str>();
    ref rm.set("k", .Ok(5));
    var ss = List<Shape>();
    ref ss.push(.Dot);
    ref ss.push(.Circle(1.5));
    print("{rs} {b} {rm} {ss}");
}
