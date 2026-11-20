// Null narrowing and assignment: a narrowed variable can be reassigned;
// a value that may be null ends the narrowing for the rest of the region,
// a non-null one keeps it. Writes through a narrowed variable are allowed.
struct Node {
    int value;
    Shared<Node>? next;
}

struct P { int hp; }

impl P {
    fn hit(ref self) { self.hp -= 1; }
}

fn heal(ref P p) { p.hp += 10; }

fn chain() : Shared<Node>? {
    let c = new Node { value: 3, next: null };
    let b = new Node { value: 2, next: c };
    new Node { value: 1, next: b }
}

fn main() {
    // flow narrowing after `if cur == null { break; }`
    var cur = chain();
    var sum = 0;
    loop {
        if cur == null { break; }
        sum += cur.value;
        cur = cur.next;
    }
    print("loop sum {sum}, after: {cur == null}");

    // narrowing from a while condition
    cur = chain();
    var n = 0;
    while cur != null {
        n += cur.value * 10;
        cur = cur.next;
    }
    print("while {n}");

    // a non-null value keeps the narrowing
    cur = chain();
    if cur != null {
        let first = cur.value;
        cur = new Node { value: 7, next: null };
        print("first {first}, now {cur.value}");
    }

    // writes through a narrowed variable
    var P? p = P { hp: 5 };
    if p != null {
        p.hp = 7;
        ref p.hit();
        heal(ref p);
        print("hp {p.hp}");
    }
    print("{p}");

    // a check after the assignment narrows again
    cur = chain();
    if cur != null {
        cur = cur.next;
        if cur != null { print("second {cur.value}"); }
    }
}
