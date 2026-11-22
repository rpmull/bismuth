// core.startThread runs its lambda on a thread that outlives the frame of
// the function starting it, so the lambda may not capture its locals (#260)
// error: this lambda captures x by reference and runs on a thread of its own, which can outlive x
// error: this lambda captures y by reference and runs on a thread of its own, which can outlive y
// error: this lambda captures z by reference and runs on a thread of its own, which can outlive z
struct Box { int v; }
fn starter(Shared<Box> b) unsafe {
    let x = b;
    core.startThread(() => { print("{x.v}"); });
}
fn stored(int y) unsafe {
    let g = () => { print("{y}"); };
    core.startThread(g);
}
fn bigStack(int z) unsafe {
    core.startThreadStack(() => { print("{z}"); }, 1048576);
}
fn fine() unsafe {
    core.startThread(() => { var i = 1; print("{i}"); });
}
fn main() unsafe { starter(new Box { v: 7 }); stored(1); bigStack(2); fine(); }
