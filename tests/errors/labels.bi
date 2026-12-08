// What labels and goto refuse (#799): a goto backward, past a let, or out
// of a lambda or parallel for body; break and continue to a name no loop
// or block around them has, continue to a block; and a mark forgets the
// narrowing that the code a goto skipped made.
// error: 15:20: error: goto out jumps over a let or var (line 16): declare it before the goto, or after the label
// error: 18:7: error: operator + is not defined for i64? and i64
// error: 18:7: error: type mismatch: expected i64, got i64? (check for null first, or use ?? / !)
// error: 21:5: error: goto later jumps over a let or var (line 22): declare it before the goto, or after the label
// error: 28:5: error: goto back: goto only jumps forward; to go back, label a loop and continue it (`back: loop { ... continue back; ... }`)
// error: 31:21: error: break nope: no loop or block named nope around it (label one with `nope: for ...`)
// error: 32:12: error: continue blk: blk is a block, not a loop (break blk leaves it)
// error: 33:30: error: goto out: cannot leave a lambda, task or parallel for body
// error: 37:21: error: goto e: cannot leave a lambda, task or parallel for body
fn f(int? x, bool c) : int {
    if x == null { goto out; }
    let y = x + 1;
    out:
    x + 1
}
fn g(bool c) {
    goto later;
    let z = 1;
    later:
    print("{z}");
}
fn h() {
    back:
    goto back;
}
fn k() {
    for i in 0..3 { break nope; }
    blk: { continue blk; }
    parallel for i in 0..3 { goto out; }
    out:
}
fn m() {
    let f = () => { goto e; };
    e:
}
fn main() { }
