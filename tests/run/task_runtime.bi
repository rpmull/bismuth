// The task scheduler: many tasks on a few threads, channels, locks held
// across waits, select, cancellation and timeouts.
import std.io.fs;
import std.time;

async fn sleeper(int i) : int {
    sleep(20.ms);
    i
}

fn relay(Chan<int> from, Sender<int> to) {
    for v in from { to.send(v * 2); }
}

async fn holdLock(Mutex<List<int>> m, int id) {
    m.lock((ref List<int> xs) => {
        ref xs.push(id);
        // still holding the lock: other tasks wait without blocking threads
        sleep(2.ms);
        ref xs.push(id);
    });
}

async fn forever() : str {
    sleep(60.s);
    "slept"
}

async fn receiver(Chan<int> c) : str {
    let v = c.recv();
    v == null ? "woken with nothing" : "got {v}"
}

fn main() {
    // ten thousand tasks sleeping at once
    var ts = List<Task<int>>();
    for i in 0..10000 { ref ts.push(spawn sleeper(i)); }
    var sum = 0;
    for t in ts { sum += await t; }
    print("10000 sleepers: {sum}");
    if fs.exists("/proc/self/task") {
        // Linux: still a handful of threads, not one per task
        let n = fs.listDir("/proc/self/task").or(List<str>()).len();
        print("threads bounded: {n < 64}");
    } else {
        print("threads bounded: true");
    }

    // a pipeline: the output channel closes when its last Sender is gone
    let input = Chan<int>.new(4);
    let output = Chan<int>.unbounded();
    var stages2 = List<Task<void>>();
    for k in 0..3 { ref stages2.push(spawn relay(input.clone(), output.sender())); }
    for i in 1..=100 { input.send(i); }
    input.close();
    for s in stages2 { await s; }
    var total = 0;
    var count = 0;
    for v in output {
        total += v;
        count += 1;
    }
    print("pipeline: {count} values, total {total}, closed {output.isClosed()}");

    // a lock held across a sleep: each task's two pushes stay together
    let m = Mutex<List<int>>.new(List<int>());
    var hs = List<Task<void>>();
    for id in 0..8 { ref hs.push(spawn holdLock(m.clone(), id)); }
    for h in hs { await h; }
    let xs = m.get();
    var paired = xs.len() == 16;
    var i = 0;
    while i + 1 < xs.len() {
        if xs[i] != xs[i + 1] { paired = false; }
        i += 2;
    }
    print("lock held across sleep: {paired}");

    // cancelling wakes a sleeping task and a waiting receiver at once: both
    // unwind at their wait, with no result (awaiting them would panic)
    let f = spawn forever();
    let c = Chan<int>.new();
    let r = spawn receiver(c.clone());
    sleep(10.ms);
    let woke = time.now();
    f.cancel();
    r.cancel();
    f.wait();
    r.wait();
    print("cancelled while sleeping {f.cancelled()}; receiver unwound {r.cancelled()}; at once {woke.elapsed() < 5.s}");

    // select and race
    var sel = List<Task<int>>();
    ref sel.push(spawn sleeper(1));
    let quick = spawn sleeper(2);
    print("race: {await race(timeout(1.ms), quick)}");
    ref sel.push(spawn sleeper(3));
    let first = await select(sel);
    print("select: {first >= 0 && first < 2}");

    // timeouts
    let empty = Chan<str>.new(1);
    print("recvTimeout: {empty.recvTimeout(5.ms) ?? "timed out"}");
    print("trySend: {empty.trySend("a")} {empty.trySend("b")}");
    print("sendTimeout: {empty.sendTimeout("c", 5.ms)}");

    // blocking work hands its thread over: the timer still fires on time
    let tick = spawn sleeper(7);
    let busy = spawn blocking(() => {
        sleepRaw(30000000);
        1
    });
    print("blocking: {await busy}, timer {await tick}");
}
