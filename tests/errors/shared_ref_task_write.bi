// A Shared<T> passed as a ref T writes the object behind the handle, so a
// parallel for that does it with a handle other iterations hold is
// refused, as a ref method call through the handle is (#775).
// error: 9:14: error: parallel for: the body writes to the P behind a Shared handle that other threads also hold (in the loop body, shared_ref_task_write.bi:9); share writable state through Mutex<T>, Atomic<T> or Chan<T>, or use reduce
struct P { int hp = 1; }
fn bump(ref P p) { p.hp += 1; }
fn main() {
    let p = new P {};
    parallel for i in 0..4 { bump(ref p); }
}
