// error: operator * is not defined for integer literal and Money
struct Money { int cents; }
fn main() {
    let m = 2 * Money { cents: 1 };
}
