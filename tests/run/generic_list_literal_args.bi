// a list literal passed to a generic List<T> parameter infers T
fn first<T>(List<T> xs) : T? { xs.first() }

fn total<T: Num>(List<T> xs, T zero) : T {
    var s = zero;
    for x in xs { s = s + x; }
    s
}

fn main() {
    print("{first([1, 2]) ?? 0} {first(["a", "b"]) ?? "-"} {total([1.5, 2.5], 0.0)} {total([3, 4], 0)}");
}
