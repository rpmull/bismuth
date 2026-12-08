// A loop over a place inside an object behind a Shared handle whose body
// can free it through another handle to that object runs over a copy
// (#785); a loop over a map, or for ref, which writes through its
// elements, cannot, and is refused.
// error: 17:5: error: the loop over p.m, inside an object behind a Shared handle, can change P.m through a handle (in the loop body, shared_view_loop.bi:17), which may be the same object: the change could free the elements the loop holds (loop over a copy of p.m, or apply the changes after the loop)
// error: 19:5: error: the loop over p.items, inside an object behind a Shared handle, can change P.items through a handle (in wipeAll, shared_view_loop.bi:13), which may be the same object: the change could free the elements the loop holds (loop over a copy of p.items, or apply the changes after the loop)
struct P {
    List<str> items;
    Map<str, int> m;
    int hp = 0;
    fn wipe(ref self) { self.items = []; self.m = Map<str, int>(); }
}
fn wipeAll(Shared<P> h) { ref h.wipe(); }
fn main() {
    let p = new P { items: ["a"], m: Map<str, int>() };
    var q = p;
    for k, v in p.m { ref q.wipe(); }
    for k, v in p.m { q.hp += v; }
    for s in ref p.items { wipeAll(q); }
}
