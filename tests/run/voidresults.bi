// Frontend regressions: Result's methods on `void ! E` (Ok(v) binding a
// void payload, `.or(())` passing a void argument), a `return` running a
// defer inside a loop that later breaks, and a field of `f()?` used in a
// larger expression.
enum E { Bad(str why) }

struct R {
    int n;
    str text;
    List<int> xs;
}

fn check(int x) : void ! E {
    if x < 0 { return E.Bad("negative {x}"); }
}

fn make(int x) : R ! E {
    check(x)?;
    R { n: x, text: "r{x}", xs: [x, x + 1] }
}

fn all(int k) : void ! E {
    check(k)?;
    check(k).expect("checked");
    check(k).unwrap();
    check(k)
}

fn countTo(int k) : int ! E {
    var log = List<str>();
    defer print("deferred {log.len}");
    var n = 0;
    loop {
        n += 1;
        if n > 100 { return E.Bad("too many"); }
        if n == k { break; }
        ref log.push("x");
    }
    n
}

fn keep<T>(T x) : T { x }

fn noisy() { print("noisy ran"); }

fn main() : void ! E {
    check(-4).or(());
    check(4).or(());
    check(-5).or(noisy());
    check(-6).orElse(e => print("orElse {e}"));
    keep(());
    keep(noisy());
    print("{check(-7).isOk()} {check(7).isOk()} {check(-7).isErr()} {check(7).isErr()}");
    print("{check(1).isOk()} {check(-1).isErr()} {check(-2).err()}");
    match check(-3) {
        Ok(v) => print("ok"),
        Err(e) => print("err {e}"),
    }
    match check(3) {
        Ok(v) => print("ok"),
        Err(e) => print("err {e}"),
    }
    print("{all(2)} {all(-2)}");
    print("{countTo(3)}");
    print("{countTo(500)}");
    print("{(make(4)?).text} {(make(5)?).xs} {(make(6)?).n + 1}");
    let t = (make(7)?).text;
    print(t);
    print("{make(-1)}");
}
