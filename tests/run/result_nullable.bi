// A T? as the Ok of a T? ! E keeps its null: returned as a variable, as a
// tail expression, as a literal null, and passed up through ?.
enum E { Bad }

fn fromVar(bool some) : str? ! E {
    var str? out = null;
    if some { out = "x"; }
    out
}

fn fromReturn(bool some) : int? ! E {
    let int? out = some ? 3 : null;
    return out;
}

fn fromLiteral(bool some) : int? ! E {
    if some { return 4; }
    null
}

fn fromMatch(int k) : str? ! E {
    let str? none = null;
    match k {
        0 => none,
        1 => "one",
        _ => E.Bad,
    }
}

fn passed(bool some) : int? ! E {
    let v = fromLiteral(some)?;
    v
}

fn show(str? v) : str { v ?? "null" }

fn main() {
    print("var {show(fromVar(false).or("err"))} {show(fromVar(true).or("err"))}");
    print("return {fromReturn(false).or(-1) ?? -9} {fromReturn(true).or(-1) ?? -9}");
    print("literal {fromLiteral(false).or(-1) ?? -9} {fromLiteral(true).or(-1) ?? -9}");
    print("match {show(fromMatch(0).or("err"))} {show(fromMatch(1).or("err"))} {fromMatch(2).isErr()}");
    print("passed {passed(false).or(-1) ?? -9} {passed(true).or(-1) ?? -9}");
    match fromVar(false) {
        Ok(v) => print("ok, null {v == null}"),
        Err(e) => print("err"),
    }
}
