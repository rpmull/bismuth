// A T passed to a view parameter of a T? that has no flag (Shared<T>?,
// Weak<T>?, str?) is viewed where it is, not copied into a T? of its own
// (#800): the callee reads the same values either way, a handle's count
// is not touched by the call, what the callee keeps is its own, and a str
// made from zeroed memory is still the empty str, not null.

struct P {
    int hp = 3;

    virtual fn kind(view self) : int { 0 }
}

struct D : P {
    int extra = 9;
}

struct H {
    Shared<P> a;
    str name;
    List<Shared<P>> ps;
    str? maybe = null;
    Shared<P>? opt = null;
    Weak<P> w;
}

fn peek(view Shared<P>? p) : int { p != null ? p.hp : -1 }
fn count(view Shared<P>? p) : int { p != null ? p.refCount() : -1 }
fn peekW(view Weak<P>? p) : int { p != null ? (p.get() != null ? 1 : 0) : -1 }
fn peekS(view str? s) : int { s != null ? s.len() : -1 }
fn keep(view Shared<P>? p) : Shared<P>? { p }
fn keepS(view str? s) : str? { s }
fn both(view Shared<P>? p, view str? s) : str { "{peek(p)}/{peekS(s)}/{s ?? "null"}" }
fn mk() : Shared<P> { new P { hp: 11 } }
fn mkS(int n) : str { "x".repeat(n) }

fn main() {
    var a = new P { hp: 5 };
    var h = H { a: a, name: "abc", ps: [new P { hp: 1 }, new P { hp: 2 }], w: a.weak() };
    print("{peek(h.a)} {peek(a)} {peek(h.ps[1])} {peek(mk())} {peek(null)} {peek(h.opt)}");
    print("{peekS(h.name)} {peekS("lit")} {peekS(mkS(4))} {peekS(null)} {peekS(h.maybe)} {peekS("")}");
    print("{peekW(h.w)} {peekW(a.weak())} {peekW(null)}");
    // the call holds no handle of its own: a and h.a are the two there are
    print("{count(h.a)} {count(a)} {count(mk())} {a.refCount()}");
    // a narrowed nullable is the T it holds
    h.opt = new P { hp: 8 };
    let o = h.opt;
    if o != null { print("{peek(o)} {count(o)}"); }
    // a str from zeroed memory is the empty str, not null
    let taken = mem.take(h.name);
    print("{peekS(h.name)} {taken} {both(h.a, h.name)}");
    h.name = "again";
    // what the callee keeps is its own handle
    let k = keep(h.a);
    let ks = keepS(h.name);
    h.a = new P { hp: 77 };
    h.name = "changed";
    print("{k!.hp} {ks ?? "null"} {peek(h.a)} {peekS(h.name)} {a.refCount()}");
    for p in h.ps { print("{peek(p)}"); }
    // a handle to a derived struct still converts (and is held for the call)
    let d = new D {};
    print("{both(d, "s{d.extra}")} {d.refCount()}");
}
