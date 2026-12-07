// A view or a loop reached through a postfix ! next to a ref of what
// holds it is accepted when the callee or the body leaves the nullable
// alone: it only reads, or changes another field (#782;
// tests/errors/view_unwrap_overlap.bi has the refused ones).
struct Q {
    List<str> items;
    int n = 0;
}
struct W {
    Q? q = null;
    Shared<Q>? h = null;
    int calls = 0;
}
fn readOnly(view str v, view W w) : int { v.len() + w.calls }
fn count(view str v, ref W w) : int {
    w.calls += 1;
    v.len()
}
fn bumpHandle(view str v, ref W w) : int {
    var h = w.h;
    if h != null { h.n += 1; }
    v.len()
}
fn main() {
    var w = W { q: Q { items: ["one", "three"] }, h: new Q { items: ["four", "seven"] } };
    var n = readOnly(w.q!.items[0], w) + count(w.q!.items[1], ref w) + count(w.h!.items[0], ref w);
    n += bumpHandle(w.q!.items[0], ref w);
    for x in w.h!.items {
        w.calls += 1;
        n += count(x, ref w);
    }
    for x in w.q!.items {
        n += x.len() + count(x, ref w);
    }
    let copy = w.h!.items[1];
    w.h = null;
    print("{n} {w.calls} {copy} {w.h == null}");
}
