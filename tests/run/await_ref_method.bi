// await ref c.bump() awaits an async method that mutates its receiver;
// it was a parse error ("expected expression, found 'ref'").
struct Counter {
    int n;

    async fn bump(ref self) : int {
        self.n += 1;
        self.n
    }

    async fn add(ref self, int k) : int ! str {
        if k < 0 { return "negative"; }
        self.n += k;
        self.n
    }
}

fn run(ref Counter c) : int ! str {
    let s = await ref c.add(10)?;
    let t = await ref c.add(-1)?;
    s + t
}

fn main() {
    var c = Counter { n: 0 };
    let a = await ref c.bump();
    let b = await ref c.bump();
    print("{a} {b} {c.n}");
    match run(ref c) {
        Ok(v) => print("ok {v}"),
        Err(e) => print("err {e} {c.n}"),
    }
}
