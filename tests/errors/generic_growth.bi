// A generic that uses itself with an ever deeper type argument would be
// instantiated forever; bic hung on these (#160). Instances may nest type
// arguments 64 levels deep.
// error: 10:8: error: generic struct A is instantiated with type arguments nested over 64 levels deep: does it use itself with an ever deeper type argument (like A<List<T>> in A<T>)?
// error: 11:8: error: generic struct M is instantiated with type arguments nested over 64 levels deep
// error: 15:32: error: generic fn f is instantiated with type arguments nested over 64 levels deep: does it call itself with an ever deeper type argument (like f<List<T>> in f<T>)?
// error: 17:23: error: generic fn g is instantiated with type arguments nested over 64 levels deep
// error: 4 error(s)
// Neither the incomplete instances nor the bodies that made them add errors.
struct A<T> { List<A<List<T>>> xs; }
struct M<T> {
    T v;
    fn grow(view self) : int { let m = M<List<T>> { v: List<T>() }; m.grow() }
}
fn f<T>(T x) : int { f<List<T>>(List<T>()) }
fn g<T>(T x) : int { h(x) }
fn h<T>(T x) : int { g(Shared<T>.new(x)) }

fn main() {
    let a = A<int> { xs: List<A<List<int>>>() };
    let m = M<int> { v: 1 };
    print("{a} {m.grow()} {f(1)} {g(1)}");
}
