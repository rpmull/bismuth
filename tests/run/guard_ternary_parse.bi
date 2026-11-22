// Match guards ending in a name were read as lambdas (`"a" if ok => 1`),
// c ? .A : .B was read as c?.A (#259, #250), and blocking of a void
// function failed inside std (#250).
enum E { A, B, C }

fn pick(int n) : E { n == 0 ? .A : n == 1 ? .B : .C }

fn guard(str s, bool ok) : int { match s { "a" if ok => 1, "b" if (ok) => 2, _ => 0 } }

fn half(int? x) : int? {
    // ? then .name on the next line still propagates the error
    let v = x?
        .abs();
    v / 2
}

fn main() {
    print("{guard("a", true)} {guard("a", false)} {guard("b", true)} {guard("c", true)}");
    print("{pick(0) == E.A} {pick(1) == E.B} {pick(9) == E.C}");
    print("{half(-8) ?? 0} {half(null) ?? 0}");
    blocking(() => print("void blocking"));
    print("{blocking(() => 7)}");
}
