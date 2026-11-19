// Block arms of a match whose value converts to the match's type (#22):
// an error into a result, a T into a T?, an error into a wider error.
enum Er { A(str why), B }
enum Wide { from Er, Other }

fn so(bool fail) : void ! Er {
    if fail { return Er.A("todo"); }
}

fn op(bool fail) : int ! Er {
    match so(fail) {
        Ok => { let one = 1; one },
        Err(e) => { let kept = e; kept },
    }
}

fn wide(bool fail) : int ! Wide {
    match so(fail) {
        Ok => 2,
        Err(e) => { print("widen"); e },
    }
}

fn maybe(int n) : int? {
    match n {
        0 => null,
        _ => { let doubled = n * 2; doubled },
    }
}

fn label(int n) : str? {
    match n {
        1 => { let s = "one"; s },
        _ => null,
    }
}

fn nested(bool a, bool b) : int ! Er {
    match so(a) {
        Ok => match so(b) {
            Ok => 3,
            Err(e) => { e },
        },
        Err(e) => { e },
    }
}

fn main() {
    print("op {op(true)}");
    print("op {op(false)}");
    print("wide {wide(true)}");
    print("wide {wide(false)}");
    print("maybe {maybe(0) ?? -1} {maybe(21) ?? -1}");
    print("label {label(1) ?? "none"} {label(2) ?? "none"}");
    print("nested {nested(false, false)} {nested(false, true)} {nested(true, false)}");
    var total = 0;
    for i in 0..1000 {
        match op(i % 2 == 0) {
            Ok(v) => { total += v; },
            Err(e) => { total += 10; },
        }
    }
    print("total {total}");
}
