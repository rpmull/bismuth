// A task that catches panics ends alone; the program goes on.
async fn risky(int i) : int {
    catchPanics();
    let xs = [1, 2, 3];
    // an explicit panic: --unchecked builds drop the index check
    if i >= xs.len() { panic("index {i} out of range for length {xs.len()}"); }
    xs[i] * 10
}

async fn awaitsPanicked(Task<int> t) : int {
    catchPanics();
    await t
}

fn main() {
    let ok = spawn risky(1);
    let bad = spawn risky(7);
    bad.wait();
    print("ok: {await ok}, bad panicked: {bad.panicked() ?? "no"}");
    print("ok panicked: {ok.panicked() ?? "no"}");
    let chain = spawn awaitsPanicked(bad.clone());
    chain.wait();
    print("awaiting it: {chain.panicked() ?? "no"}");
    // the program and its scheduler keep working
    var ts = List<Task<int>>();
    for i in 0..100 { ref ts.push(spawn risky(i % 4)); }
    var panics = 0;
    for t in ts {
        t.wait();
        if t.panicked() != null { panics += 1; }
    }
    print("panics: {panics} of 100");
}
