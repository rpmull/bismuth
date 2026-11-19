// `ref x.method()?` parses as `(ref x.method())?`, and `ref x.method()!`
// as `(ref x.method())!`: the postfix applies to the ref-marked call.
enum Full { NoRoom }

struct Buf {
    List<int> items;
    int cap;
}

impl Buf {
    fn put(ref self, int x) : int ! Full {
        if self.items.len >= self.cap { return Full.NoRoom; }
        ref self.items.push(x);
        self.items.len
    }

    fn take(ref self) : int? { ref self.items.pop() }
}

fn fill(ref Buf b, int n) : int ! Full {
    var last = 0;
    for i in 0..n {
        last = ref b.put(i * 10)?;
    }
    ref b.put(99)?;
    last + 1
}

fn main() {
    var b = Buf { items: List<int>(), cap: 4 };
    print("{fill(ref b, 2)}");
    print("{fill(ref b, 5)}");
    print("{b.items}");
    let top = ref b.take()!;
    print("top {top} left {b.items.len}");
    print("{(ref b.put(7)).or(0)}");
}
