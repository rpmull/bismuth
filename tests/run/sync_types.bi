// std.sync: Oneshot, Notify, Semaphore, RwLock, Watch, Broadcast,
// CancelToken, WaitGroup and Barrier between tasks.
import std.sync;

async fn answer(sync.Oneshot<str> o) {
    sleep(5.ms);
    o.send("forty-two");
}

async fn limited(sync.Semaphore sem, Atomic<int> inside, Atomic<int> peak) {
    sem.with(() => {
        let n = inside.add(1) + 1;
        loop {
            let p = peak.load();
            if n <= p || peak.compareSwap(p, n) { break; }
        }
        sleep(3.ms);
        inside.sub(1);
    });
}

async fn reader(sync.RwLock<List<int>> l) : int {
    var n = 0;
    l.read((view List<int> xs) => { n = xs.len(); });
    n
}

async fn watcher(sync.Watcher<str> w) : List<str> {
    var seen = List<str>();
    while ref w.changed() {
        let v = w.get();
        ref seen.push(v);
        if v == "stop" { break; }
    }
    seen
}

async fn subscriber(sync.Subscriber<int> s) : int {
    var sum = 0;
    for v in s { sum += v; }
    sum
}

async fn worker(sync.CancelToken t, sync.WaitGroup wg) : str {
    let r = await t.cancelled();
    wg.done();
    r ? "stopped by token" : "task cancelled"
}

async fn atBarrier(sync.Barrier b, Atomic<int> leaders) {
    var round = 0;
    while round < 3 {
        if b.wait() { leaders.add(1); }
        round += 1;
    }
}

fn main() {
    // Oneshot
    let o = sync.Oneshot<str>.new();
    let a = spawn answer(o.clone());
    print("oneshot: {o.recv() ?? "none"}, again: {o.tryRecv() ?? "none"}, send twice: {o.send("x")}");
    await a;

    // Notify: a permit stored when nobody waits
    let n = sync.Notify.new();
    n.notifyOne();
    print("notify: {n.waitTimeout(1.s)} {n.waitTimeout(5.ms)}");

    // Semaphore: at most 3 inside at once
    let sem = sync.Semaphore.new(3);
    let inside = Atomic<int>.new(0);
    let peak = Atomic<int>.new(0);
    var ts = List<Task<void>>();
    for i in 0..12 { ref ts.push(spawn limited(sem.clone(), inside.clone(), peak.clone())); }
    for t in ts { await t; }
    print("semaphore: peak {peak.load()}, available {sem.available()}, try 4: {sem.tryAcquire(4)}");

    // RwLock
    let l = sync.RwLock<List<int>>.new(List<int>());
    l.write((ref List<int> xs) => { ref xs.push(1); ref xs.push(2); });
    let r1 = spawn reader(l.clone());
    let r2 = spawn reader(l.clone());
    print("rwlock: {await r1} {await r2} {l.get().len()}");

    // Watch: watchers see the latest value
    let wch = sync.Watch<str>.new("start");
    let wt = spawn watcher(wch.watch());
    sleep(5.ms);
    wch.send("one");
    sleep(5.ms);
    wch.send("stop");
    print("watch: {await wt}");

    // Broadcast: every subscriber gets every value
    let bc = sync.Broadcast<int>.new(128);
    let s1 = spawn subscriber(bc.subscribe());
    let s2 = spawn subscriber(bc.subscribe());
    for i in 1..=100 { bc.send(i); }
    bc.close();
    print("broadcast: {await s1} {await s2}");
    let lag = sync.Broadcast<int>.new(4);
    var sub = lag.subscribe();
    for i in 0..10 { lag.send(i); }
    print("lagging: first {(ref sub.tryRecv()) ?? -1}, missed {sub.lagged()}");

    // CancelToken and WaitGroup
    let root = sync.CancelToken.new();
    let wg = sync.WaitGroup.new();
    wg.add(2);
    let w1 = spawn worker(root.child(), wg.clone());
    let w2 = spawn worker(root.clone(), wg.clone());
    sleep(5.ms);
    root.cancel();
    print("waitgroup: {wg.waitTimeout(5.s)}; {await w1}; {await w2}; child after cancel: {root.child().isCancelled()}");

    // Barrier: one leader per round
    let b = sync.Barrier.new(4);
    let leaders = Atomic<int>.new(0);
    var bs = List<Task<void>>();
    for i in 0..4 { ref bs.push(spawn atBarrier(b.clone(), leaders.clone())); }
    for t in bs { await t; }
    print("barrier: {leaders.load()} leaders in 3 rounds");
}
