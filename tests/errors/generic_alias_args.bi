// error: Pair expects 2 type argument(s), got 1
type Pair<A, B> = (A, B);
fn main() {
    let Pair<int> p = (1, 2);
}
