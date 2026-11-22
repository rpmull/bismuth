// A loop with no condition whose only wait is a sleep with its result
// ignored spins once its task is cancelled: sleep returns false at once.
// bic warns; the error at the end makes the check fail, so the runner
// sees the warning.
// error: 9:14: warning: sleep returns false once the task is cancelled, and this loop ignores it
// error: 21:18: error: type mismatch
fn poll(Atomic<int> n) {
    loop {
        sleep(1.ms);
        n.add(1);
    }
}

fn polite(Atomic<int> n) {
    loop {
        if !sleep(1.ms) { break; }
        n.add(1);
    }
}

fn bad() : int { "not an int" }
