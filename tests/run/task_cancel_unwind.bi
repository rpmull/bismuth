// A cancelled task unwinds at its next wait (#382): sleep, await,
// channels and std.sync's waits stop it there, running its defers and
// drops on the way out, and a task it awaits is cancelled with it.
import std.sync;

struct Guard {
    str name;
    Chan<str> log;
    fn drop(ref self) { self.log.send("drop {self.name}"); }
}

// drain prints what the tasks logged, in order.
fn drain(Chan<str> log) {
    loop {
        let m = log.tryRecv();
        if m == null { break; }
        print(m);
    }
}

// ---- Semaphore: a blocked acquire unwinds, taking and releasing nothing

fn holder(sync.Semaphore sem, sync.Notify go, Chan<str> log) {
    sem.acquire();
    defer sem.release();
    log.send("holder has the permit");
    go.wait();
}

fn careless(sync.Semaphore sem, Chan<str> log) {
    defer log.send("careless unwound");
    // the result ignored: a wait that unwinds never reaches the section
    sem.acquire();
    log.send("careless in the section without the permit");
    sem.release();
}

fn careful(sync.Semaphore sem, Chan<str> log) {
    sem.acquire();
    defer sem.release();
    log.send("careful has the permit");
}

fn semaphore(Chan<str> log) {
    let sem = sync.Semaphore.new(1);
    let go = sync.Notify.new();
    let h = spawn holder(sem, go, log);
    sleep(10.ms);
    let c = spawn careless(sem, log);
    sleep(10.ms);
    c.cancel();
    c.wait();
    log.send("careless cancelled {c.cancelled()}, permits {sem.available()}");
    go.notifyOne();
    h.wait();
    log.send("holder done, permits {sem.available()}");
    let k = spawn careful(sem, log);
    k.wait();
    log.send("careful done, permits {sem.available()}");
    drain(log);
}

// ---- defers and drops run, innermost first, through every frame

fn deep(int n, Chan<str> log) {
    let g = Guard { name: "frame {n}", log: log };
    defer log.send("defer {n}");
    if n == 0 {
        loop { sleep(1.ms); }
    }
    deep(n - 1, log);
    log.send("frame {n} went on (wrong)");
}

fn defers(Chan<str> log) {
    let t = spawn deep(2, log);
    sleep(10.ms);
    t.cancel();
    t.wait();
    drain(log);
}

// ---- a cancelled parent cancels the task it awaits

async fn child(Chan<str> log) : int {
    let g = Guard { name: "child", log: log };
    sleep(10.s);
    log.send("child slept on (wrong)");
    7
}

fn parent(Chan<str> log) {
    let g = Guard { name: "parent", log: log };
    let n = await child(log);
    log.send("parent got {n} (wrong)");
}

fn spawnedChild(Chan<int> never, Chan<str> log) : int {
    defer log.send("spawned child unwound");
    let v = never.recv();
    v ?? 0
}

fn parentOfSpawned(Chan<int> never, Chan<str> log) {
    let t = spawn spawnedChild(never, log);
    let v = await t;
    log.send("parent of spawned got {v} (wrong)");
}

fn parents(Chan<str> log) {
    let p = spawn parent(log);
    sleep(10.ms);
    p.cancel();
    p.wait();
    log.send("parent cancelled {p.cancelled()}");
    let never = Chan<int>(1);
    let q = spawn parentOfSpawned(never, log);
    sleep(10.ms);
    q.cancel();
    q.wait();
    drain(log);
}

// ---- sleep, recvTimeout and the std.sync waits tell a cancel from a timeout

fn poller(Chan<int> ch, Chan<str> log) {
    defer log.send("poller unwound");
    loop {
        let v = ch.recvTimeout(5.ms);
        if v == null { continue; }   // a timeout: poll again
        log.send("poller got {v}");
    }
}

fn waiters(Chan<str> log) {
    let ch = Chan<int>(4);
    let p = spawn poller(ch, log);
    ch.send(1);
    sleep(20.ms);
    p.cancel();
    p.wait();
    log.send("poller cancelled {p.cancelled()}");

    let n = sync.Notify.new();
    let w = sync.Watch<int>.new(0);
    let wg = sync.WaitGroup.new();
    wg.add(1);
    let tok = sync.CancelToken.new();
    let one = sync.Oneshot<int>.new();
    let b = sync.Broadcast<int>.new();
    let List<Task<void>> ts = [
        spawn waitNotify(n, log),
        spawn waitWatch(w, log),
        spawn waitGroup(wg, log),
        spawn waitToken(tok, log),
        spawn waitSend(log),
        spawn waitOneshot(one, log),
        spawn waitBroadcast(b, log),
        spawn waitRecv(log),
    ];
    sleep(10.ms);
    for t in ts {
        t.cancel();
        t.wait();
    }
    drain(log);
}

fn waitOneshot(sync.Oneshot<int> one, Chan<str> log) {
    defer log.send("oneshot wait unwound");
    let v = one.recv();
    log.send("oneshot got {v} (wrong)");
}

fn waitBroadcast(sync.Broadcast<int> b, Chan<str> log) {
    defer log.send("broadcast wait unwound");
    var s = b.subscribe();
    let v = ref s.recv();
    log.send("broadcast got {v} (wrong)");
}

fn waitRecv(Chan<str> log) {
    defer log.send("recv unwound");
    let empty = Chan<int>(1);
    for v in empty { log.send("received {v} (wrong)"); }
    log.send("recv loop ended (wrong)");
}

fn waitNotify(sync.Notify n, Chan<str> log) {
    defer log.send("notify wait unwound");
    n.wait();
    log.send("notified (wrong)");
}

fn waitWatch(sync.Watch<int> w, Chan<str> log) {
    defer log.send("watch wait unwound");
    var r = w.watch();
    ref r.changed();
    log.send("changed (wrong)");
}

fn waitGroup(sync.WaitGroup wg, Chan<str> log) {
    defer log.send("wait group wait unwound");
    wg.wait();
    log.send("group done (wrong)");
}

fn waitToken(sync.CancelToken tok, Chan<str> log) {
    defer log.send("token wait unwound");
    let ignored = await tok.cancelled();
    log.send("token cancelled (wrong)");
}

fn waitSend(Chan<str> log) {
    defer log.send("full send unwound");
    let full = Chan<int>(1);
    full.send(1);
    full.send(2);
    log.send("sent to a full channel (wrong)");
}

// ---- the rest: a lock taken in a closure is released, a never-returning
// loop unwinds, a result half built is dropped, cleanup does not wait

fn locker(Mutex<int> m, Chan<str> log) {
    m.lock(n => {
        n += 1;
        sleep(10.s);
        n += 100;
    });
    log.send("locker went on (wrong)");
}

fn serve(Chan<int> jobs, Chan<str> log) : never {
    defer log.send("server unwound");
    loop {
        let j = jobs.recv() ?? 0;
        log.send("served {j}");
    }
}

// runServe calls a never-returning loop, which returns when it unwinds.
fn runServe(Chan<int> jobs, Chan<str> log) {
    defer log.send("runServe unwound");
    serve(jobs, log);
}

struct Pair {
    Guard a;
    Guard b;
}

fn makePair(Chan<str> log) : Pair {
    Pair { a: Guard { name: "first half", log: log }, b: slowGuard(log) }
}

fn slowGuard(Chan<str> log) : Guard {
    sleep(10.s);
    Guard { name: "second half (wrong)", log: log }
}

fn halfBuilt(Chan<str> log) {
    let p = makePair(log);
    log.send("pair built (wrong)");
}

fn slowCleanup(Chan<str> log) {
    defer {
        let ok = sleep(5.s);
        log.send("cleanup sleep returned {ok} at once");
    }
    sleep(10.s);
}

fn rest(Chan<str> log) {
    let m = Mutex<int>(0);
    let l = spawn locker(m, log);
    sleep(10.ms);
    l.cancel();
    l.wait();
    log.send("lock free again {m.tryLock(n => { n += 0; })}, value {m.get()}");

    let jobs = Chan<int>(4);
    let s = spawn runServe(jobs, log);
    jobs.send(1);
    sleep(10.ms);
    s.cancel();
    s.wait();

    let h = spawn halfBuilt(log);
    sleep(10.ms);
    h.cancel();
    h.wait();

    let c = spawn slowCleanup(log);
    sleep(10.ms);
    let t0 = core.nowNanos();
    c.cancel();
    c.wait();
    log.send("cleanup quick {core.nowNanos() - t0 < 1000000000}");

    // race cancels the slower task, which unwinds
    let first = await race(timeout(5.ms), spawn slowGuard(log));
    log.send("race winner {first}");
    drain(log);
}

// ---- an unsafe body runs on, so its call may return a real value while the
// task unwinds: dropped once, also when it is a temporary of the statement

fn lateGuard(str name, Chan<str> log) : Guard unsafe {
    sleep(10.s);
    Guard { name: name, log: log }
}

fn maybeGuard(str name, Chan<str> log) : Guard ! str unsafe {
    sleep(10.s);
    Guard { name: name, log: log }
}

fn nameLen(view Guard g) : int { g.name.len() }

fn lateArg(Chan<str> log) {
    let n = nameLen(lateGuard("late argument", log));
    log.send("late argument used {n} (wrong)");
}

fn lateMatch(Chan<str> log) {
    match maybeGuard("late match", log) {
        Ok(g) => log.send("late match used {g.name} (wrong)"),
        Err(e) => log.send("late match failed {e} (wrong)"),
    }
}

fn lateField(Chan<str> log) {
    let s = lateGuard("late field", log).name;
    log.send("late field used {s} (wrong)");
}

fn lateLocal(Chan<str> log) {
    let g = lateGuard("late local", log);
    log.send("late local used {g.name} (wrong)");
}

fn lateValues(Chan<str> log) {
    let List<Task<void>> ts = [spawn lateArg(log), spawn lateMatch(log), spawn lateField(log), spawn lateLocal(log)];
    sleep(10.ms);
    for t in ts {
        t.cancel();
        t.wait();
    }
    drain(log);
}

fn main() {
    let log = Chan<str>(64);
    print("-- semaphore");
    semaphore(log);
    print("-- defers");
    defers(log);
    print("-- parents");
    parents(log);
    print("-- waits");
    waiters(log);
    print("-- rest");
    rest(log);
    print("-- late values");
    lateValues(log);
}
