// A capturing lambda returned through another local, a ternary, or a
// local set from a block, if, ternary or match outlives what it
// captures (#215).
// error: 11:5: error: this lambda captures n by reference and is returned, so it would outlive n
// error: 13:44: error: this lambda captures n by reference and is returned, so it would outlive n
// error: 16:5: error: this lambda captures n by reference and is returned, so it would outlive n
// error: 20:5: error: this lambda captures n by reference and is returned, so it would outlive n
fn viaLocal(int n) : fn() : int {
    let g = () => n;
    let h = g;
    h
}
fn ternary(int n, bool c) : fn() : int { c ? () => n : () => 0 }
fn viaBlock(int n) : fn() : int {
    let g = { () => n };
    g
}
fn viaTernary(int n) : fn() : int {
    let g = n > 0 ? () => n : () => 0;
    g
}
fn main() {
    print("{viaLocal(1)()} {ternary(2, true)()} {viaBlock(3)()} {viaTernary(4)()}");
}
