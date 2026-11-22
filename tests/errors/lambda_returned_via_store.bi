// A capturing lambda returned through a local it was stored into after
// its declaration (an assignment or a ref push) outlives what it
// captures (#215).
// error: 10:5: error: this lambda captures n by reference and is returned, so it would outlive n
// error: 15:5: error: this lambda captures n by reference and is returned, so it would outlive n
// error: 22:5: error: this lambda captures n by reference and is returned, so it would outlive n
fn reassigned(int n) : fn() : int {
    var h = () => 0;
    h = () => n;
    h
}
fn pushed(int n) : List<fn() : int> {
    var List<fn() : int> l = [];
    ref l.push(() => n);
    l
}
fn chained(int n) : fn() : int {
    var h = () => 0;
    var g = () => 1;
    g = () => n;
    h = g;
    h
}
fn main() {
    print("{reassigned(1)()} {pushed(2)[0]()} {chained(3)()}");
}
