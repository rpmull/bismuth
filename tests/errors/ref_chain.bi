// `ref` before a method chain marks its last call: a mutating call earlier
// in the chain needs its own parentheses, and the error says so.
// error: 15:18: error: pop mutates b, but the ref before this chain marks the call after it: put it in parentheses: `(ref b.pop(...))` and the rest of the chain after
// error: 17:14: error: pop mutates b: mark the call with ref (`ref b.pop(...)`)
struct Box {
    List<int> xs;
    fn pop(ref self) : int ! str {
        let v = ref self.xs.pop();
        if v == null { return "empty"; }
        v
    }
}
fn main() {
    var b = Box { xs: [1, 2, 3] };
    let a = ref b.pop().or(0);
    let c = (ref b.pop()).or(0);
    let d = b.pop().or(0);
    print("{a} {c} {d}");
}
