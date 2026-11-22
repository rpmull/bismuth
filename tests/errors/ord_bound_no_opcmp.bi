// error: NoOrd does not satisfy Ord (required by type parameter T)
// A struct without opCmp is not ordered, so it doesn't meet T: Ord.
struct NoOrd {
    int a;
}

fn firstOf<T: Ord>(T a, T b) : T { a }

fn main() { print("{firstOf(NoOrd { a: 1 }, NoOrd { a: 2 })}"); }
