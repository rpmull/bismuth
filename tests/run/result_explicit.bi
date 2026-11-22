// .Ok(...) and .Err(...) build a result where a bare value would be
// ambiguous, and work wherever a result is expected (#289)

enum ParseErr { Empty, from int }

fn word(int n) : str ! str {
    if n == 0 { return .Err("empty"); }
    if n > 3 { return .Err("too long: {n}"); }
    .Ok("x".repeat(n))
}

fn maybe(bool some) : str? ! str {
    if !some { return .Ok(null); }
    .Ok("here")
}

fn code(int n) : int ! ParseErr {
    // an int would fit ParseErr's `from int` variant too
    if n <= 0 { return .Err(ParseErr.Empty); }
    .Ok(n * 2)
}

fn show(int n) : str {
    match word(n) {
        Ok(v) => "ok {v}",
        Err(e) => "err {e}",
    }
}

fn main() {
    print("{show(0)} | {show(2)} | {show(5)}");
    print("{maybe(false).or("x") ?? "null"} {maybe(true).or("x") ?? "null"}");
    print("{code(-3)} {code(0)} {code(4)}");
    let str ! str r = .Err("bound");
    let List<int ! str> rs = [.Ok(1), .Err("two")];
    print("{r.isErr()} {rs[0].or(0)} {rs[1].isErr()}");
}
