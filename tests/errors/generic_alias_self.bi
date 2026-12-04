// error: type Nest is defined in terms of itself
type Nest<T> = List<Nest<T>>;
fn main() {
    let Nest<int> x = [];
}
