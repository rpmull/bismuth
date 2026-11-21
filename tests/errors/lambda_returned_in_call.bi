// A capturing lambda returned inside what a call builds around it (an enum
// variant, a helper's struct, a spawned task) outlives the locals it
// captures (#156).
// error: 14:11: error: this lambda captures local by reference and is returned, so it would outlive local
// error: 18:9: error: this lambda captures local by reference and is returned, so it would outlive local
// error: 22:5: error: this lambda captures local by reference and is returned, so it would outlive local
// error: 26:5: error: this lambda captures n by reference and is returned, so it would outlive n
enum Holder { H(fn() : int f) }
struct Box { fn() : int f; }
fn wrap(fn() : int f) : Box { Box { f: f } }
fn run(fn() : int f) : int { f() }
fn variant(int n) : Holder {
    var local = n;
    Holder.H(() => local + 1)
}
fn helper(int n) : Box {
    var local = n;
    wrap(() => local + 1)
}
fn spawned() : Task<int> {
    var local = 41;
    spawn run(() => { local += 1; local })
}
fn viaLocal(int n) : Box {
    let b = wrap(() => n);
    b
}
// fine: the call does not keep the lambda, or it captures nothing
fn called(int n) : int { run(() => n + 1) }
fn plain() : Box { wrap(() => 7) }
fn main() {
    print("{called(1)} {plain().f()}");
}
