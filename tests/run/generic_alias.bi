// Generic type aliases: type Name<T> = ...; is the type it names with the
// arguments filled in, so the alias and its expansion mix freely.

struct Ref<T> {
    u32 id = 0xFFFFFFFF;

    fn isSet(view self) : bool { self.id != 0xFFFFFFFF }
    fn of(u32 id) : Ref<T> { Ref<T> { id: id } }
}

type Handle<T> = Ref<T>;
type Pair<A, B> = (A, B);
type Same<T> = Pair<T, T>;            // an alias of an alias
type Grid<T> = List<List<T>>;
type Maybe<T> = T?;
type Checked<T> = T ! str;
type Pred<T> = fn(T) : bool;
type IntPair = Same<int>;             // a plain alias of a generic one

struct Enemy { int hp = 3; }

struct Holder {
    Handle<Enemy> target = Handle<Enemy> {};
    Handle<Enemy> other = {};
}

fn swapped<T>(Same<T> p) : Same<T> { (p.1, p.0) }

fn half(int n) : Checked<int> {
    if n % 2 != 0 { return "odd"; }
    n / 2
}

fn main() {
    var h = Holder {};
    h.target = Handle<Enemy> { id: 7 };
    let Ref<Enemy> same = h.target;
    let r = Handle<Enemy>.of(9);
    let IntPair p = (1, 2);
    let Grid<int> g = [[1, 2], [3]];
    let Maybe<str> m = null;
    let Pred<int> even = n => n % 2 == 0;
    print("{h.target.isSet()} {h.other.isSet()} {same.id} {r.id}");
    print("{swapped(p)} {swapped(("a", "b"))} {g.len()} {g[0].len()}");
    print("{m ?? "none"} {even(4)} {half(4).or(-1)} {half(3).isErr()}");
}
