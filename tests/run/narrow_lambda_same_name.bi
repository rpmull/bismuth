// A lambda assigning a variable of the same name in another match arm
// turned off null narrowing of an unrelated local (#259).
fn g(str? x) : str? { x }
fn run(fn() f) { f(); }

fn f(str name, str? a) : str {
    match name {
        "x" => { let v = g(a); if v == null { return "none"; } v },
        _ => { var str? v = null; run(() => { v = "y"; }); v ?? "" },
    }
}

fn main() {
    print(f("x", "q"));
    print(f("x", null));
    print(f("z", null));
}
