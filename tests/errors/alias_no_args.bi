// error: Hp takes no type arguments
type Hp = int;
fn main() {
    let Hp<str> hp = 1;
}
