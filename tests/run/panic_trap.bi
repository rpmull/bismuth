// core.panicTrap: a panic in the body comes back as its message and the
// program goes on, from frames deep below it, nested traps, a trap in a
// task that parks inside it (and may resume on another worker), and many
// in a row (each restoring the registers its capture saved).

fn boom(int i) : int {
    let List<int> xs = [1, 2, 3];
    // an explicit panic: --unchecked builds drop the index check
    if i >= xs.len() { panic("index {i} out of range for length {xs.len()}"); }
    xs[i]
}

fn deep(int n, int i) : int {
    if n > 0 { return deep(n - 1, i) + 1; }
    boom(i)
}

fn worker(int id) : str {
    let r = core.panicTrap(() => {
        sleep(1.ms);
        yieldNow();
        if id % 3 == 0 { panic("task {id}"); }
    });
    r ?? "-"
}

fn main() {
    var total = 0;
    let m = core.panicTrap(() => {
        total += boom(1);
        total += deep(50, 7);
        total += 100;
    });
    print("caught: {m ?? "none"}; total {total}; trapped after: {core.panicTrapped()}");

    let ok = core.panicTrap(() => { total += boom(2); });
    print("no panic: {ok ?? "none"}; total {total}");

    let outer = core.panicTrap(() => {
        let inner = core.panicTrap(() => { assert(false, "inner"); });
        print("inner: {inner ?? "none"}; still trapped: {core.panicTrapped()}");
        panic("index 0 out of range for length 0");
    });
    print("outer: {outer ?? "none"}; trapped after: {core.panicTrapped()}");

    var caught = 0;
    for k in 0..10000 {
        let r = core.panicTrap(() => {
            if k % 2 == 0 { panic("p{k}"); }
        });
        if (r != null) == (k % 2 == 0) { caught += 1; }
    }
    print("in a loop: {caught} of 10000 as expected");

    var List<Task<str>> ts = List<Task<str>>();
    for i in 0..48 { ref ts.push(spawn worker(i)); }
    var inTasks = 0;
    for i, t in ts {
        let s = await t;
        if s == "task {i}" { inTasks += 1; }
    }
    print("in tasks: {inTasks} of 16; trapped after: {core.panicTrapped()}");
}
