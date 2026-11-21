// A generic call where a nullable is expected: the arguments decide the
// type parameters and the result widens (let int? b = id(v) is id<int>);
// the expected type still gives what the arguments leave open (#164).

fn id<T>(T x) : T { x }

fn pick<T>(T a, T b, bool first) : T { first ? a : b }

fn none<T>() : T? { null }

fn show(str? s) : str { s ?? "none" }

fn main() {
    let int v = 5;
    let int? a = v;
    let int? b = id(v);
    print("{a} {b}");
    print(show(id("x")));
    let i8? small = id(5);
    print("{small}");
    let str? s = pick("p", "q", false);
    print("{s}");
    let int? o = 3;
    let int? same = id(o);
    let int? n = id(null);
    print("{same} {n}");
    let int? z = none();
    print("{z}");
    let List<int>? xs = id([1, 2, 3]);
    print("{xs}");
    let f64? half = id(0.5);
    print("{half}");
}
