// x! of a nullable place is the storage x holds: assignments, ref
// arguments, mutating methods and ref loops through it change the value
// inside the T? (or the object a Shared<T>? points to) in place, and
// panic when x is null (#774).
import std.core;

struct P {
    int hp = 1;
    List<int> xs;
    vec3 pos = vec3(0.0, 0.0, 0.0);
    (int, int) pair = (1, 2);
    [3]int arr = [1, 2, 3];
}
struct W {
    Shared<P>? q = null;
    P? v = null;
    int? n = null;
    str? s = null;
    List<int>? l = null;
}
struct C {
    int x = 0;
    fn touch(ref self) { self.x += 1; }
}
struct B {
    Shared<C>? c = null;
    C? inl = null;
}
struct A {
    Shared<B>? b = null;
}
fn bump(ref int x) { x += 1; }
fn grow(ref List<int> xs) { ref xs.push(100); }
fn setP(ref P p) { p.hp = 77; }
fn heal(ref W w) {
    w.v!.hp += 1;
    w.q!.hp += 1;
}
fn main() {
    var w = W { q: new P { xs: [1, 2] }, v: P { xs: [3] }, n: 5, s: "hi", l: [1] };
    w.q!.hp = 5;
    w.q!.hp += 2;
    w.q!.xs[0] = 9;
    ref w.q!.xs.push(4);
    bump(ref w.q!.hp);
    w.q!.pos.x = 2.5;
    w.q!.pair.0 = 8;
    w.q!.arr[1] = 20;
    w.v!.hp = 7;
    w.v!.hp *= 3;
    ref w.v!.xs.push(1);
    w.v!.xs[0] += 30;
    bump(ref w.v!.hp);
    grow(ref w.v!.xs);
    w.v!.pos.y = 4.5;
    w.v!.pair.1 = 9;
    w.v!.arr[2] = 30;
    setP(ref w.v!);
    bump(ref w.n!);
    w.n! += 10;
    w.n! = w.n! * 2;
    w.s! = "there";
    ref w.l!.push(2);
    grow(ref w.l!);
    w.l![0] = 42;
    for x in ref w.l! { x += 1; }
    for x in ref w.v!.xs { x *= 2; }
    heal(ref w);
    print("{w.q!.hp} {w.q!.xs} {w.q!.pos} {w.q!.pair} {w.q!.arr}");
    print("{w.v!.hp} {w.v!.xs} {w.v!.pos} {w.v!.pair} {w.v!.arr}");
    print("{w.n!} {w.s!} {w.l!}");
    var P? local = P { xs: [] };
    local!.hp = 3;
    ref local!.xs.push(6);
    print("{local!.hp} {local!.xs}");
    // nested handles and list elements
    var top = A { b: new B { c: new C {}, inl: C {} } };
    top.b!.c!.x = 4;
    top.b!.c!.x += 1;
    top.b!.inl!.x = 9;
    var List<Shared<C>?> handles = [new C {}, null];
    handles[0]!.x = 7;
    ref handles[0]!.touch();
    var List<C?> values = [C {}, null];
    values[0]!.x = 3;
    ref values[0]!.touch();
    print("{top.b!.c!.x} {top.b!.inl!.x} {handles[0]!.x} {values[0]!.x}");
    // a null one panics at the write, before anything is stored
    var W empty = W {};
    let a = core.panicTrap(() => { empty.v!.hp = 1; });
    let b = core.panicTrap(() => { empty.n! = 1; });
    let c = core.panicTrap(() => { bump(ref empty.q!.hp); });
    let d = core.panicTrap(() => { values[1]!.x = 2; });
    let msg = "unwrapped a null value";
    print("{(a ?? "-").endsWith(msg)} {(b ?? "-").endsWith(msg)} {(c ?? "-").endsWith(msg)} {(d ?? "-").endsWith(msg)} {empty.n == null}");
}
