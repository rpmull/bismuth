// A struct literal right after `for ... in`, `if`, `while` and `match`:
// `{ ident :` can't start a block, so it is read as the literal.
struct Countdown { int n; }

impl Countdown {
    fn next(ref self) : int? {
        if self.n == 0 { return null; }
        self.n -= 1;
        self.n + 1
    }
}

struct Pt { int x; int y; }

struct Box<T> { T v; }

impl Pt {
    fn sum(view self) : int { self.x + self.y }
}

fn main() {
    for i in Countdown { n: 3 } {
        print("tick {i}");
    }
    for i in Countdown { n: 0 } {}
    if Pt { x: 1, y: 2 }.sum() == 3 {
        print("sum 3");
    }
    if Pt { x: 1, y: 2 } == Pt { x: 1, y: 2 } { print("equal"); }
    var k = 0;
    while k < Pt { x: 2, y: 1 }.sum() { k += 1; }
    print("k {k}");
    match Pt { x: 4, y: 5 } {
        p => print("matched {p.x} {p.y}"),
    }
    if Box<int> { v: 7 }.v == 7 { print("generic"); }
    let empty = 1;
    if empty == 1 {}
    for j in 0..2 { print("j {j}"); }
}
