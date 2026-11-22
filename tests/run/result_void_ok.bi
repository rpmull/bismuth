// A bare .Ok is the success of a void ! E, as .Ok(v) is for T ! E (#349)

fn check(bool bad) : void ! str {
    if bad { return .Err("bad"); }
    return .Ok;
}

fn later(int n) : void ! str {
    var void ! str r = .Ok;
    if n > 2 { r = .Err("too big: {n}"); }
    r
}

fn maybe(bool some) : (void ! str)? {
    if some { return .Ok; }
    null
}

fn main() {
    print("{check(true).isErr()} {check(false).isOk()}");
    match later(5) {
        Ok(_) => print("ok"),
        Err(e) => print("err {e}"),
    }
    print("{later(1).isOk()} {maybe(true) != null} {maybe(false) == null}");
}
