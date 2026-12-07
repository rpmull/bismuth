// A view reached through a postfix ! next to a ref of what holds it, or
// a loop over a list reached through one whose body changes the holder:
// x! is the storage x holds, so the callee or the body can free what the
// view or the loop reads (#782). Callees and bodies that leave the
// nullable alone are fine (tests/run/view_unwrap_ok.bi).
// error: 40:22: error: w.q!.items[...] is passed by view and w by ref to one call, and setInline can change w.q
// error: 41:20: error: w.h!.items[...] is passed by view and w by ref to one call, and dropHandle can change w.h
// error: 42:17: error: w.h!.items[...] is passed by view and w by ref to one call, and viaDrop can change w.h
// error: 43:19: error: w.q!.name is passed by view and w by ref to one call, and setInline can change w.q
// error: 44:20: error: w.h!.name is passed by view and w by ref to one call, and dropHandle can change w.h
// error: 45:20: error: w.q!.items[...] is passed by view and w by ref to one call, and clearItems can change w.q.items
// error: 46:9: error: w.q!.items and w overlap: one call cannot take both by ref
// error: 48:26: error: cannot change w.h inside a for loop over w.h!.items
// error: 52:23: error: cannot pass w by ref inside a for loop over w.q!.items, and setInline can change w.q
// error: 55:40: error: cannot change w.q!.items inside a for loop over it
struct Q {
    str name;
    List<str> items;
}
struct W {
    Q? q = null;
    Shared<Q>? h = null;
}
fn setInline(view str v, ref W w) : int {
    w.q = Q { name: "", items: List<str>() };
    v.len()
}
fn dropHandle(view str v, ref W w) : int {
    w.h = null;
    v.len()
}
fn viaDrop(view str v, ref W w) : int { dropHandle(v, ref w) }
fn clearItems(view str v, ref W w) : int {
    ref w.q!.items.clear();
    v.len()
}
fn both(ref List<str> items, ref W w) { }
fn main() {
    var w = W { q: Q { name: "a name long enough to be on the heap", items: ["a string long enough to be on the heap"] }, h: new Q { name: "another name that lives on the heap", items: ["another string that lives on the heap"] } };
    var n = setInline(w.q!.items[0], ref w);
    n += dropHandle(w.h!.items[0], ref w);
    n += viaDrop((w.h)!.items[0], ref w);
    n += setInline(w.q!.name, ref w);
    n += dropHandle(w.h!.name, ref w);
    n += clearItems(w.q!.items[0], ref w);
    both(ref w.q!.items, ref w);
    for x in w.h!.items {
        if x.len() > 3 { w.h = null; }
        n += x.len();
    }
    for x in w.q!.items {
        n += setInline(x, ref w);
    }
    for x in w.q!.items {
        if x.len() > 3 { ref w.q!.items.push("more"); }
    }
    print("{n}");
}
