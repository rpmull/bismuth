// error: pair expects 2 type argument(s), got 3
// error: cannot infer type parameter B; give it explicitly
fn pair<A, B>(A a) : str { "{core.typeName<A>()} {core.typeName<B>()}" }
fn main() {
    print(pair<int, str, bool>(1));
    print(pair<int>(1));
}
