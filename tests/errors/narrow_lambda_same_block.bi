// A lambda in the block that declares v can still null it, so v stays
// nullable there even though another block's lambda has a v of its own (#259).
// error: 15:43: error: type mismatch: expected str, got str?
fn g(str? x) : str? { x }
fn run(fn() f) { f(); }

fn f(bool b, str? a) : str {
    if b {
        var str? v = null;
        run(() => { v = "y"; });
        return v ?? "";
    }
    var v = g(a);
    if v == null { return "none"; }
    run(() => { v = null; }); let str s = v;
    s
}

fn main() { print(f(false, "x")); }
