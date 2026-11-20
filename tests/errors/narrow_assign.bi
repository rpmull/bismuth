// Assigning a possibly-null value to a narrowed variable ends the
// narrowing, and is refused across a loop boundary; a variable a lambda
// assigns is not narrowed at all.
// error: 15:20: error: cur may be null
// error: 21:13: error: cannot assign a nullable value to cur here
// error: 28:18: error: p may be null
// error: 32:19: error: cannot pass by ref q while it is narrowed
struct Node { int value; Shared<Node>? next; }
struct P { int hp; }
fn clear(ref P? p) { p = null; }
fn main() {
    var Shared<Node>? cur = new Node { value: 1, next: null };
    while cur != null {
        if cur.value > 0 { cur = cur.next; }
        print("{cur.value}");
    }
    cur = new Node { value: 1, next: null };
    if cur != null {
        for i in 0..2 {
            print("{cur.value}");
            cur = cur.next;
        }
    }
    var P? p = P { hp: 1 };
    let f = () => { p = null; };
    if p != null {
        f();
        print("{p.hp}");
    }
    var P? q = P { hp: 2 };
    if q != null {
        clear(ref q);
        print("{q.hp}");
    }
}
