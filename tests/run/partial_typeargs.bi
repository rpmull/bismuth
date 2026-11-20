// Explicit type arguments may be fewer than a generic function's type
// parameters: the leading ones are given and the rest are inferred from
// the arguments, for free functions, static functions and overloaded
// methods.
fn convertAll<T, S>(List<S> xs, fn(S) : T f) : List<T> {
    var out = List<T>();
    for x in xs { ref out.push(f(x)); }
    out
}

fn describe<T, A, B>(A a, B b) : str { "{core.typeName<T>()}({core.typeName<A>()} {a}, {core.typeName<B>()} {b})" }

struct Table {
    str name;

    fn get<T>(view self) : str { "{self.name}: {core.typeName<T>()}" }
    fn get<T, A>(view self, A a) : str { "{self.name}: {core.typeName<T>()} where {core.typeName<A>()} {a}" }
    fn get<T, A, B>(view self, A a, B b) : str { "{self.name}: {core.typeName<T>()} where {core.typeName<A>()} {a}, {core.typeName<B>()} {b}" }

    fn make<T, A>(A seed) : List<T> { List<T>() }
}

fn main() {
    let List<int> xs = [1, 2, 3];
    let fs = convertAll<f64>(xs, x => f64(x) / 2.0);
    print("{fs.len} {fs[2]:.1}");
    print(describe<bool>("ryan", 7));
    print(describe<bool, str>("ryan", u8(7)));
    print(describe<bool, str, i32>("ryan", 7));
    let t = Table { name: "scores" };
    print(t.get<str>());
    print(t.get<str>(1000));
    print(t.get<str>("ryan", 2.5f32));
    print(t.get<str, i16>(1000));
    print("{Table.make<str>(1).len}");
}
