// error: Pair expects 2 type argument(s), got 0
type Pair<A, B> = (A, B);
fn main() {
    let Pair p = (1, 2);
}
