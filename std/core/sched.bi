// The task scheduler behind `spawn` and `await`: M:N, many tasks on a few
// OS threads, as Go's and Tokio's runtimes are.
//
// Each task runs on a fiber, a small stack of its own (reserved, so only
// the pages a task touches cost memory). Worker threads, one per core,
// take fibers from their own run queue (taking from the global queue and
// stealing half of another worker's when theirs is empty) and switch to
// them. A fiber that waits (a socket, a timer, a channel, another task)
// parks: it switches back to its worker, which runs something else, and a
// waker later puts it back on a run queue. Sockets wait in one poller per
// process (epoll on Linux, kqueue on macOS, AFD and an I/O completion port
// on Windows), so thousands of idle connections cost no threads.
//
// A task that blocks its thread instead (a long computation, a blocking C
// call, a file read) is noticed by the monitor thread after 10 ms, which
// then lets another thread take over the waiting work, so blocking code
// keeps working as it did when each task had a thread. `blocking(f)` hands
// the thread over at once, for calls known to block.
//
// The per-OS pieces (switching stacks, the poller, threads) are in
// sched_unix.bi, sched_linux.bi, sched_darwin.bi and sched_windows.bi.

const RT_MAXW = 512;            // worker threads at most, blocked ones included
const RT_RQ = 256;              // a worker's run queue, in fibers
const RT_STACK = 1048576;       // a fiber's reserved stack
const RT_FREE_STACKS = 1024;    // idle fibers kept with their stacks
const RT_HANDOFF_NS = 10000000; // a task holding its thread this long is handed off
const RT_POLL_STALE_NS = 100000; // the monitor polls when no worker has for this long
const RT_VACANT_MAX_NS = 1000000; // and backs off to this while its polls find nothing
const RT_QUIET_NS = 500000000;  // a quiet program's monitor looks this often, unless a fiber runs
const RT_RUNNEXT_NS = 3000;      // a busy worker's woken fiber may be stolen after this long
const RT_THREAD_SPIN_NS = 50000; // a thread spins this long for a wake before it sleeps
const RT_WORKER_SPIN_NS = 20000; // a spinning worker with nothing to run looks this long before it sleeps
const RT_COOP_NS = 2000000;      // a task running this long without a wait yields at its next yieldIfLong
const RT_IDLE_LOOK_NS = 1000000000; // an idle worker looks around this often
const RT_RETIRE_NS = 10000000000;   // a surplus worker idle this long ends its thread
const RT_TRIM_NS = 500000000;    // the monitor looks for idle fibers' stacks to trim this often
const RT_TRIM_AGE = 2;           // trims a fiber parked or pooled through this many of its looks
const RT_TRIM_MARGIN = 16384;    // kept below where a fiber switched out (its frame, and more)
const RT_DEPTHS = 7;             // stack depth buckets: up to 16 KiB, 32, 64, 128, 256, 512, 1024

// a fiber's park state (word & 3)
const FS_RUNNING = 0;
const FS_WAITING = 1;  // about to park: wakers may claim it, the worker requeues
const FS_PARKED = 2;   // parked: a waker that claims it requeues it
const FS_WOKEN = 3;    // claimed by a waker (the reason is in bits 2-3)

// why a parked fiber woke
const WAKE_OK = 0;
const WAKE_TIMEOUT = 1;
const WAKE_CANCEL = 2;
const WAKE_CLOSED = 3;

// what the worker does after a fiber switches back to it
const AFTER_PARK = 1;
const AFTER_YIELD = 2;
const AFTER_EXIT = 3;
const AFTER_PANIC = 4;

// Fiber is a task's stack and saved registers. Fibers are pooled and
// their structs never freed, so a stale wake (one whose generation no
// longer matches) is always safe to attempt.
struct Fiber {
    *u8 ctx;          // saved context: a jmp_buf (Unix) or the OS fiber (Windows)
    *u8 stack;        // the stack's mapping (Unix), null until first run
    int started;      // 1 once the stack has been entered
    int guarded;      // 1 when a guard page sits below the stack (Unix)
    *TaskBlock task;  // the task it runs, null while pooled
    int word;         // atomic: gen << 4 | reason << 2 | state
    *Fiber link;      // run queue and pool link
    *Fiber all;       // the next of every fiber made (Sched.fibers)
    *u8 sp;           // where it last switched out: below this less RT_TRIM_MARGIN, nothing is in use
    int trimming;     // atomic: 1 while the monitor trims its stack; runFiber waits before switching to it
    int trimmed;      // 1: trimmed since it last ran
    int idleGen;      // Sched.trimGen when it last parked or went to the pool
    int resident;     // bytes its stack holds, as last measured (its share of stackCommitted)
    int high;         // the deepest its stack has been seen to go, bytes
    int highRun;      // the code address of the spawn site whose task it ran when high was seen
    int lastRun;      // the code address of the spawn site of its current or last task
}

struct Worker {
    int id;
    *u8 ctx;          // the worker's own context (its thread's stack)
    *u8 uc;           // a ucontext buffer for starting fibers (Unix)
    *Fiber cur;
    int after;
    *int afterLock;
    *int rq;          // RT_RQ fiber pointers, as ints
    int rqHead;       // atomic: advanced by the owner and by stealers
    int rqTail;       // atomic: written by the owner only
    int runnext;      // atomic: a fiber to run next (the one just woken)
    int tick;         // atomic: fibers started, for the monitor
    int tickAt;       // when tick last changed (monitor's view)
    int seenTick;     // monitor's last look at tick
    int handoff;      // atomic: 1 while counted as blocked
    int spinning;
    int rng;
    *Fiber cache;     // idle fibers kept by this worker (no lock)
    int ncache;
    *u8 scratch;      // scratch64k's buffer, allocated on first use
    int idleSince;    // when it went idle without running a fiber since (0: it has run one)
    int retired;      // atomic: 1 while its thread has ended and newWorker may reuse it
    int spinUntil;    // when its spin for work ends (spinForWork; 0: not spinning)
    int heapGen;      // heapTrimGen when it last trimmed its heap while busy
    int coopTick;     // tick when yieldIfLong first looked during this run
    int coopSince;    // and when
}

struct Sched {
    int started;      // atomic: 0, 1 starting, 2 running
    int lock;         // spin lock: global queue
    *Fiber gHead;
    *Fiber gTail;
    int gLen;         // atomic
    *int workers;     // RT_MAXW Worker pointers, as ints
    int nworkers;     // atomic: Worker slots, retired ones included
    int nretired;     // atomic: workers whose thread ended (or is ending)
    int target;
    int nidle;        // atomic: parked on idle or in the poller
    int nblocked;     // atomic
    int nspinning;    // atomic
    int spinner;      // atomic: 1 while a worker waits in spinForWork
    int polling;      // atomic: a worker waits in the poller
    int pollBlocked;  // atomic: 1 while that worker is blocked there (idleWait), not just looking
    int ioWaiters;    // atomic: tasks parked until a descriptor is ready
    int lastPoll;     // atomic: when a worker last left the poller, ns
    Sync mon;         // the monitor's long sleep, cut short by pollerLeft
    int monLong;      // atomic: 1 while the monitor sleeps its long tick on mon
    int monDeep;      // atomic: 1 while it sleeps through a quiet spell, which runFiber ends
    int pollUntil;    // atomic: its deadline (0: none)
    Sync idle;
    int wakes;        // guarded by idle: wake-ups for parked workers
    int sleepers;     // guarded by idle
    // fiber pool
    int poolLock;
    *Fiber pool;      // idle fibers with stacks, most recently used first
    int npool;
    *Fiber cold;      // idle fibers whose stack pages were given back
    int ncold;        // guarded by poolLock: fibers on cold
    int nfibers;      // atomic: fibers made (never freed)
    int nwarm;        // atomic: fibers whose stack holds pages (started, not cooled since)
    int fibers;       // atomic: the latest fiber made (as bits), the head of Fiber.all
    // stack trimming (fibersTrim) and figures
    int trimGen;      // atomic: the monitor's looks for stacks to trim
    int trimAt;       // when it last looked (the monitor's)
    int stackCommitted; // atomic: bytes stacks hold, as last measured (or estimated)
    int stackTrimmed; // atomic: bytes of stack pages given back so far
    int stackHigh;    // atomic: the deepest any stack has been seen to go
    [7]int stackDepths; // atomic: fibers by the deepest their stack was seen to go (RT_DEPTHS buckets)
    // timers: a binary min-heap of (when, fiber, gen), guarded by tlock
    int tlock;
    *int tWhen;
    *int tFiber;
    *int tGen;
    *int tSlot;       // where the entry's index is kept (a Timer's idx field)
    int tLen;
    int tCap;
    int tNext;        // atomic: earliest deadline, 0 when none
}

fn sched() : *Sched unsafe { core.static<Sched>("rt.sched") }

// ---------------------------------------------------------------- helpers

fn ptrBits(*u8 p) : int unsafe {
    var q = p;
    mem.cast<int>(mem.addr(q))[0]
}

fn bitsPtr(int x) : *u8 unsafe { mem.offset(mem.null<u8>(), x) }

fn fiberBits(*Fiber f) : int unsafe { ptrBits(mem.cast<u8>(f)) }
fn bitsFiber(int x) : *Fiber unsafe { mem.cast<Fiber>(bitsPtr(x)) }

fn spinLock(*int l) unsafe {
    if core.atomicCas(l, 0, 1) { return; }
    var n = 0;
    loop {
        while core.atomicLoad(l) != 0 {
            n += 1;
            if n > 64 {
                sysYield();
                n = 0;
            }
        }
        if core.atomicCas(l, 0, 1) { return; }
    }
}

fn spinUnlock(*int l) unsafe { core.atomicStore(l, 0); }

// curWorker is the worker running on this thread, null off the scheduler.
fn curWorker() : *Worker unsafe {
    if !tlsReady() { return mem.null<Worker>(); }
    mem.cast<Worker>(tlsGet())
}

// curFiber is the fiber running on this thread, null outside a task.
fn curFiber() : *Fiber unsafe {
    let w = curWorker();
    if mem.isNull(w) { return mem.null<Fiber>(); }
    w[0].cur
}

// inTask reports whether the caller runs as a scheduled task (on a fiber),
// where waits park the task instead of blocking the thread.
fn inTask() : bool unsafe { !mem.isNull(curFiber()) }

// ---------------------------------------------------------------- start

fn schedStart() unsafe {
    let s = sched();
    if core.atomicLoad(mem.addr(s[0].started)) == 2 { return; }
    if !core.atomicCas(mem.addr(s[0].started), 0, 1) {
        while core.atomicLoad(mem.addr(s[0].started)) != 2 { sysYield(); }
        return;
    }
    if !tlsReady() { tlsInit(); }
    s[0].idle = syncNew();
    s[0].mon = syncNew();
    s[0].workers = mem.cast<int>(calloc(RT_MAXW, 8));
    s[0].target = workerCount();
    if s[0].target > RT_MAXW / 2 { s[0].target = RT_MAXW / 2; }
    s[0].tCap = 64;
    s[0].tWhen = mem.cast<int>(calloc(64, 8));
    s[0].tFiber = mem.cast<int>(calloc(64, 8));
    s[0].tGen = mem.cast<int>(calloc(64, 8));
    s[0].tSlot = mem.cast<int>(calloc(64, 8));
    pollInit();
    var i = 0;
    while i < s[0].target {
        newWorker(false);
        i += 1;
    }
    core.atomicStore(mem.addr(s[0].started), 2);
    threadStart(3, mem.null<u8>());
}

// newWorker starts one more worker thread; false at RT_MAXW. A spinning
// one starts out looking for work, counted in nspinning by the caller.
fn newWorker(bool spinning) : bool unsafe {
    let s = sched();
    // a retired worker's slot first: its Worker is never freed (the monitor
    // and stealers may still look at it), so it gets a new thread
    if core.atomicLoad(mem.addr(s[0].nretired)) > 0 {
        let n = core.atomicLoad(mem.addr(s[0].nworkers));
        var i = 0;
        while i < n {
            let w = workerAt(i);
            if !mem.isNull(w) && core.atomicLoad(mem.addr(w[0].retired)) == 1 && core.atomicCas(mem.addr(w[0].retired), 1, 0) {
                core.atomicAdd(mem.addr(s[0].nretired), -1);
                w[0].spinning = spinning ? 1 : 0;
                w[0].idleSince = 0;
                threadStart(2, mem.cast<u8>(w));
                return true;
            }
            i += 1;
        }
    }
    let id = core.atomicAdd(mem.addr(s[0].nworkers), 1);
    if id >= RT_MAXW {
        core.atomicAdd(mem.addr(s[0].nworkers), -1);
        return false;
    }
    let w = mem.cast<Worker>(calloc(1, mem.size<Worker>()));
    w[0].id = id;
    w[0].rq = mem.cast<int>(calloc(RT_RQ, 8));
    w[0].rng = id * 2654435761 + 1;
    w[0].spinning = spinning ? 1 : 0;
    ctxWorkerInit(w);
    core.atomicStore(mem.offset(s[0].workers, id), ptrBits(mem.cast<u8>(w)));
    threadStart(2, mem.cast<u8>(w));
    true
}

fn workerAt(int i) : *Worker unsafe {
    mem.cast<Worker>(bitsPtr(core.atomicLoad(mem.offset(sched()[0].workers, i))))
}

// ---------------------------------------------------------------- run queues

// rqPut puts f on w's queue, moving half of a full queue to the global one.
fn rqPut(*Worker w, *Fiber f) unsafe {
    loop {
        let h = core.atomicLoad(mem.addr(w[0].rqHead));
        let t = w[0].rqTail;
        if t - h < RT_RQ {
            core.atomicStore(mem.offset(w[0].rq, t % RT_RQ), fiberBits(f));
            core.atomicStore(mem.addr(w[0].rqTail), t + 1);
            return;
        }
        if rqSpill(w, h, t, f) { return; }
    }
}

// rqSpill moves the older half of a full queue and f to the global queue.
fn rqSpill(*Worker w, int h, int t, *Fiber f) : bool unsafe {
    let n = (t - h) / 2;
    var [128]*Fiber batch;
    var i = 0;
    while i < n {
        batch[i] = bitsFiber(core.atomicLoad(mem.offset(w[0].rq, (h + i) % RT_RQ)));
        i += 1;
    }
    if !core.atomicCas(mem.addr(w[0].rqHead), h, h + n) { return false; }
    i = 0;
    while i + 1 < n {
        batch[i][0].link = batch[i + 1];
        i += 1;
    }
    batch[n - 1][0].link = f;
    f[0].link = mem.null<Fiber>();
    gPutList(batch[0], f, n + 1);
    true
}

fn rqGet(*Worker w) : *Fiber unsafe {
    let nx = core.atomicLoad(mem.addr(w[0].runnext));
    if nx != 0 && core.atomicCas(mem.addr(w[0].runnext), nx, 0) { return bitsFiber(nx); }
    loop {
        let h = core.atomicLoad(mem.addr(w[0].rqHead));
        let t = core.atomicLoad(mem.addr(w[0].rqTail));
        if t == h { return mem.null<Fiber>(); }
        let f = core.atomicLoad(mem.offset(w[0].rq, h % RT_RQ));
        if core.atomicCas(mem.addr(w[0].rqHead), h, h + 1) { return bitsFiber(f); }
    }
}

fn rqLen(*Worker w) : int unsafe {
    core.atomicLoad(mem.addr(w[0].rqTail)) - core.atomicLoad(mem.addr(w[0].rqHead))
}

// rqSteal takes half of v's queue into w's (w's is empty) and returns one
// of them to run; with next, also a fiber waiting in v's runnext.
fn rqSteal(*Worker w, *Worker v, bool next) : *Fiber unsafe {
    loop {
        let h = core.atomicLoad(mem.addr(v[0].rqHead));
        let t = core.atomicLoad(mem.addr(v[0].rqTail));
        let n = t - h;
        if n <= 0 {
            // a woken fiber waiting in runnext while v runs another: taken
            // when v was handed off, or when v is still on the same fiber
            // after RT_RUNNEXT_NS (it would otherwise wait for v's fiber to
            // park, or for the monitor's handoff 10 ms later)
            let nx = core.atomicLoad(mem.addr(v[0].runnext));
            if nx == 0 { return mem.null<Fiber>(); }
            if core.atomicLoad(mem.addr(v[0].handoff)) == 0 {
                if !next { return mem.null<Fiber>(); }
                let tick = core.atomicLoad(mem.addr(v[0].tick));
                let until = nowNanos() + RT_RUNNEXT_NS;
                while nowNanos() < until {}
                if core.atomicLoad(mem.addr(v[0].tick)) != tick { return mem.null<Fiber>(); }
            }
            if core.atomicCas(mem.addr(v[0].runnext), nx, 0) { return bitsFiber(nx); }
            return mem.null<Fiber>();
        }
        let take = n - n / 2;
        if take > RT_RQ / 2 { continue; } // a torn read: v's queue moved meanwhile
        let mt = w[0].rqTail;
        var i = 0;
        while i < take {
            let f = core.atomicLoad(mem.offset(v[0].rq, (h + i) % RT_RQ));
            core.atomicStore(mem.offset(w[0].rq, (mt + i) % RT_RQ), f);
            i += 1;
        }
        if core.atomicCas(mem.addr(v[0].rqHead), h, h + take) {
            // keep all but the last, which runs now
            let last = core.atomicLoad(mem.offset(w[0].rq, (mt + take - 1) % RT_RQ));
            if take > 1 { core.atomicStore(mem.addr(w[0].rqTail), mt + take - 1); }
            return bitsFiber(last);
        }
    }
}

fn gPutList(*Fiber first, *Fiber last, int n) unsafe {
    let s = sched();
    spinLock(mem.addr(s[0].lock));
    last[0].link = mem.null<Fiber>();
    if mem.isNull(s[0].gTail) { s[0].gHead = first; } else { s[0].gTail[0].link = first; }
    s[0].gTail = last;
    core.atomicAdd(mem.addr(s[0].gLen), n);
    spinUnlock(mem.addr(s[0].lock));
}

// gGet takes a fiber to run from the global queue, and moves a fair share
// of the rest to w's queue.
fn gGet(*Worker w) : *Fiber unsafe {
    let s = sched();
    if core.atomicLoad(mem.addr(s[0].gLen)) == 0 { return mem.null<Fiber>(); }
    spinLock(mem.addr(s[0].lock));
    let f = s[0].gHead;
    if mem.isNull(f) {
        spinUnlock(mem.addr(s[0].lock));
        return f;
    }
    let len = core.atomicLoad(mem.addr(s[0].gLen));
    var n = len / (s[0].target + 1);
    if n > RT_RQ / 2 { n = RT_RQ / 2; }
    let room = RT_RQ - rqLen(w);
    if n > room { n = room; }
    s[0].gHead = f[0].link;
    var took = 1;
    while took <= n && !mem.isNull(s[0].gHead) {
        let g = s[0].gHead;
        s[0].gHead = g[0].link;
        let t = w[0].rqTail;
        core.atomicStore(mem.offset(w[0].rq, t % RT_RQ), fiberBits(g));
        core.atomicStore(mem.addr(w[0].rqTail), t + 1);
        took += 1;
    }
    if mem.isNull(s[0].gHead) { s[0].gTail = mem.null<Fiber>(); }
    core.atomicAdd(mem.addr(s[0].gLen), -took);
    spinUnlock(mem.addr(s[0].lock));
    f
}

// ready makes f runnable. A fiber woken on a worker runs next there (it
// is likely the one the running fiber talks to); others go to the global
// queue. Then an idle worker is woken if work may wait for one.
fn ready(*Fiber f, bool next) unsafe {
    let w = curWorker();
    if !mem.isNull(w) && core.atomicLoad(mem.addr(w[0].handoff)) == 0 {
        // a worker between fibers with nothing queued (firing timers in
        // findWork) runs f itself right after: waking another worker for
        // it, as for every timer of an idle program, only has that one
        // look around and go back to sleep
        if next || (mem.isNull(w[0].cur) && rqLen(w) == 0) {
            // runs as soon as the current fiber waits: no other worker is
            // needed for it (the monitor hands it off if that takes long)
            let old = core.atomicXchg(mem.addr(w[0].runnext), fiberBits(f));
            if old == 0 { return; }
            rqPut(w, bitsFiber(old));
        } else {
            rqPut(w, f);
        }
    } else {
        gPutList(f, f, 1);
    }
    wakeWorker();
}

// wakeWorker gets one more worker looking for work, unless one already
// is: a parked one, the one in the poller, or a new thread.
fn wakeWorker() unsafe {
    let s = sched();
    if core.atomicLoad(mem.addr(s[0].nspinning)) != 0 { return; }
    if core.atomicLoad(mem.addr(s[0].nidle)) == 0 && activeWorkers() >= s[0].target { return; }
    if !core.atomicCas(mem.addr(s[0].nspinning), 0, 1) { return; }
    syncLock(s[0].idle);
    if s[0].sleepers > s[0].wakes {
        s[0].wakes += 1;
        // one wake for one worker: a broadcast woke every idle worker to
        // contend for the lock and go back to sleep
        syncNotifyOne(s[0].idle);
        syncUnlock(s[0].idle);
        return;
    }
    // decided under the idle lock: a worker counts in nidle only while it
    // is a sleeper (counted with sleepers under this lock) or in the poller
    // (polling set first), so with no sleeper and nobody polling no idle
    // worker is about to look for work, and a new thread is wanted only if
    // too few run. Judged from nidle alone, a worker on its way to sleep
    // looked idle and unreachable, and a thread was started beside it (#582).
    let poller = core.atomicLoad(mem.addr(s[0].polling)) != 0;
    let start = !poller && activeWorkers() < s[0].target;
    syncUnlock(s[0].idle);
    if poller {
        core.atomicAdd(mem.addr(s[0].nspinning), -1);
        pollWake();
        return;
    }
    if start && newWorker(true) { return; }
    core.atomicAdd(mem.addr(s[0].nspinning), -1);
}

fn activeWorkers() : int unsafe {
    let s = sched();
    core.atomicLoad(mem.addr(s[0].nworkers)) - core.atomicLoad(mem.addr(s[0].nretired)) - core.atomicLoad(mem.addr(s[0].nidle)) - core.atomicLoad(mem.addr(s[0].nblocked))
}

// ---------------------------------------------------------------- workers

fn workerMain(*u8 arg) : *u8 unsafe {
    let w = mem.cast<Worker>(arg);
    tlsSet(arg);
    ctxThreadInit(w);
    loop {
        let f = findWork(w);
        if mem.isNull(f) { break; }
        runFiber(w, f);
    }
    workerRetire(w);
    mem.null<u8>()
}

// workerRetire ends a surplus worker's thread (findWork found it idle for
// RT_RETIRE_NS with more workers than cores, not counting blocked ones):
// its idle fibers go to the shared pool, and its slot to newWorker.
fn workerRetire(*Worker w) unsafe {
    let s = sched();
    if !mem.isNull(w[0].cache) {
        var last = w[0].cache;
        while !mem.isNull(last[0].link) { last = last[0].link; }
        spinLock(mem.addr(s[0].poolLock));
        last[0].link = s[0].pool;
        s[0].pool = w[0].cache;
        s[0].npool += w[0].ncache;
        spinUnlock(mem.addr(s[0].poolLock));
        w[0].cache = mem.null<Fiber>();
        w[0].ncache = 0;
    }
    ctxThreadExit(w);
    // last: from here newWorker may give the Worker another thread
    core.atomicStore(mem.addr(w[0].retired), 1);
}

fn runFiber(*Worker w, *Fiber f) unsafe {
    if w[0].spinning != 0 {
        w[0].spinning = 0;
        // the last spinner found work: let another look for more, if
        // there is more. A readier that saw this worker spinning skipped
        // its own wake, and its work is visible here (both sides change
        // a counter before they look at the other's); one that comes
        // later sees no spinner and wakes a worker itself. Waking one
        // regardless cost a futex call per hand-off in a ping-pong, and
        // the woken worker found nothing and went back to sleep.
        let s = sched();
        if core.atomicAdd(mem.addr(s[0].nspinning), -1) == 1 && (core.atomicLoad(mem.addr(s[0].gLen)) > 0 || anyQueued()) { wakeWorker(); }
    }
    w[0].cur = f;
    w[0].spinUntil = 0;
    if w[0].idleSince != 0 { w[0].idleSince = 0; }
    core.atomicAdd(mem.addr(w[0].tick), 1);
    // a monitor sleeping through a quiet spell would not see f hold its
    // thread: wake it (after the add above, which its last look reads)
    if core.atomicLoad(mem.addr(sched()[0].monDeep)) != 0 { monitorWake(); }
    // the monitor may be giving back the stack below where f switched out
    // (fibersTrim): f runs only once it is done
    while core.atomicLoad(mem.addr(f[0].trimming)) != 0 { sysYield(); }
    ctxSwitchIn(w, f);
    // back on the worker's own stack
    ctxCheck(f);
    w[0].cur = mem.null<Fiber>();
    let after = w[0].after;
    w[0].after = 0;
    if after == AFTER_PARK {
        if !mem.isNull(w[0].afterLock) { spinUnlock(w[0].afterLock); }
        // parked from now (before PARKED is published): fibersTrim may
        // give back its stack below where it switched out once it has
        // stayed so
        f[0].trimmed = 0;
        f[0].idleGen = core.atomicLoad(mem.addr(sched()[0].trimGen));
        let word = core.atomicLoad(mem.addr(f[0].word));
        if word & 3 != FS_WAITING || !core.atomicCas(mem.addr(f[0].word), word, (word & -4) | FS_PARKED) {
            // woken before it was parked
            rqPut(w, f);
        }
    } else if after == AFTER_YIELD {
        gPutList(f, f, 1);
    } else if after == AFTER_EXIT {
        fiberRelease(f);
    } else if after == AFTER_PANIC {
        ctxFiberCool(f);
        fiberRelease(f);
    }
    if core.atomicLoad(mem.addr(w[0].handoff)) == 2 {
        // the monitor counted this worker as blocked: it is back
        core.atomicStore(mem.addr(w[0].handoff), 0);
        core.atomicAdd(mem.addr(sched()[0].nblocked), -1);
    }
}

// findWork returns the next fiber for w, waiting for one if there is none;
// null when w is to retire.
fn findWork(*Worker w) : *Fiber unsafe {
    let s = sched();
    // a worker that never runs out of work trims its heap once a period
    // (the monitor counts them), so blocks its tasks made that other
    // workers freed, and pages it stopped using, go back (#436)
    let gen = heapTrimGen();
    if gen != w[0].heapGen {
        w[0].heapGen = gen;
        heapTrim(0);
    }
    loop {
        // more workers running than cores (one came back from blocking):
        // this one goes idle, once its own queue is empty (nothing else
        // would run what waits there before a stealer came by) and nothing
        // waits on the global queue: idleWait returns at once while it
        // does, so with every worker surplus none would take it, poll or
        // sleep, and the program stopped whole (#623)
        if w[0].spinning == 0 && activeWorkers() > s[0].target && rqLen(w) == 0 && core.atomicLoad(mem.addr(w[0].runnext)) == 0 && core.atomicLoad(mem.addr(s[0].gLen)) == 0 {
            if heapTrim(w[0].idleSince) { continue; }
            if idleWait(w, false) { return mem.null<Fiber>(); }
            continue;
        }
        runTimers();
        // now and then the global queue first, so it is never starved
        if core.atomicLoad(mem.addr(w[0].tick)) % 61 == 0 {
            let g = gGet(w);
            if !mem.isNull(g) { return g; }
        }
        var f = rqGet(w);
        if !mem.isNull(f) { return f; }
        f = gGet(w);
        if !mem.isNull(f) { return f; }
        f = pollReadyNow(w);
        if !mem.isNull(f) { return f; }
        // look for work to steal, as one of a few spinning workers
        if w[0].spinning == 0 && 2 * core.atomicLoad(mem.addr(s[0].nspinning)) < activeWorkers() {
            w[0].spinning = 1;
            core.atomicAdd(mem.addr(s[0].nspinning), 1);
        }
        if w[0].spinning != 0 {
            f = stealWork(w);
            if !mem.isNull(f) { return f; }
            // stay awake a little longer: work readied soon (the other
            // side of a channel answering) then finds a spinner, and
            // neither side pays for a sleep and a wake
            if spinForWork(w) { continue; }
            w[0].spinning = 0;
            core.atomicAdd(mem.addr(s[0].nspinning), -1);
            // re-check after dropping out of spinning, or work readied
            // meanwhile could wait for a worker that never comes
            if core.atomicLoad(mem.addr(s[0].gLen)) > 0 || anyQueued() {
                w[0].spinning = 1;
                core.atomicAdd(mem.addr(s[0].nspinning), 1);
                continue;
            }
        }
        // out of work: trim the heap before waiting (at most every
        // HEAP_TRIM_NS / 2; all of it back once it has waited that long),
        // then look again, as work readied meanwhile may have found no
        // worker to wake
        if heapTrim(w[0].idleSince) { continue; }
        if idleWait(w, true) { return mem.null<Fiber>(); }
    }
}

// spinForWork waits up to RT_WORKER_SPIN_NS, as a spinning worker, for
// work to show up: queued for it, on the global queue, on another
// worker's queue or a timer due. Readiers that see a spinner wake no
// worker (wakeWorker), so a hand-off that comes in this window (the other
// side of a channel answering at once) costs no system call on either
// side. One worker at a time spins so, so an idle program wastes one core
// for that long at most, and none with a single worker, which would only
// take the core from the thread about to ready work.
fn spinForWork(*Worker w) : bool unsafe {
    let s = sched();
    if s[0].target < 2 { return false; }
    // one window per search: work that it then fails to take (a queue
    // emptied by another stealer) does not make it spin again
    if w[0].spinUntil == 0 { w[0].spinUntil = nowNanos() + RT_WORKER_SPIN_NS; }
    let until = w[0].spinUntil;
    if nowNanos() >= until || !core.atomicCas(mem.addr(s[0].spinner), 0, 1) {
        w[0].spinUntil = 0;
        return false;
    }
    var found = false;
    var n = 0;
    loop {
        if core.atomicLoad(mem.addr(s[0].gLen)) > 0 || rqLen(w) > 0 || core.atomicLoad(mem.addr(w[0].runnext)) != 0 {
            found = true;
            break;
        }
        n += 1;
        if n & 63 == 0 {
            let now = nowNanos();
            let next = core.atomicLoad(mem.addr(s[0].tNext));
            if anyQueued() || (next != 0 && next <= now) {
                found = true;
                break;
            }
            if now >= until {
                w[0].spinUntil = 0;
                break;
            }
        }
    }
    core.atomicStore(mem.addr(s[0].spinner), 0);
    found
}

fn stealWork(*Worker w) : *Fiber unsafe {
    let n = core.atomicLoad(mem.addr(sched()[0].nworkers));
    var round = 0;
    while round < 4 {
        var r = w[0].rng;
        r = r ^ (r << 13);
        r = r ^ (r >> 7);
        r = r ^ (r << 17);
        w[0].rng = r;
        let start = (r & 0x7fffffff) % n;
        var i = 0;
        while i < n {
            let v = workerAt((start + i) % n);
            if !mem.isNull(v) && v != w {
                // runnext only in the last round, as Go does: v is likely to
                // run it soon, and the look costs RT_RUNNEXT_NS
                let f = rqSteal(w, v, round == 3);
                if !mem.isNull(f) { return f; }
            }
            i += 1;
        }
        let g = gGet(w);
        if !mem.isNull(g) { return g; }
        round += 1;
    }
    mem.null<Fiber>()
}

fn anyQueued() : bool unsafe {
    let n = core.atomicLoad(mem.addr(sched()[0].nworkers));
    var i = 0;
    while i < n {
        let v = workerAt(i);
        if !mem.isNull(v) && (rqLen(v) > 0 || (core.atomicLoad(mem.addr(v[0].runnext)) != 0 && core.atomicLoad(mem.addr(v[0].handoff)) != 0)) { return true; }
        i += 1;
    }
    false
}

// idleWait parks the worker until there may be work: in the poller, when
// no other worker is there and poll is true, or on the idle condition.
// True when the worker is to retire instead (see mayRetire).
//
// The worker counts in nidle only once wakeWorker can reach it: after it
// has taken the poller (pollWake), or together with sleepers under the
// idle lock. Each side changes its count before it looks at the other's
// (nidle here, then gLen; gLen in a readier, then nidle), so a readier
// that sees no idle worker left its work where this one looks.
fn idleWait(*Worker w, bool poll) : bool unsafe {
    let s = sched();
    if poll && core.atomicCas(mem.addr(s[0].polling), 0, 1) {
        core.atomicAdd(mem.addr(s[0].nidle), 1);
        if core.atomicLoad(mem.addr(s[0].gLen)) > 0 {
            core.atomicAdd(mem.addr(s[0].nidle), -1);
            pollerLeft();
            return false;
        }
        var timeout = -1;
        let next = core.atomicLoad(mem.addr(s[0].tNext));
        if next != 0 {
            timeout = next - nowNanos();
            if timeout < 0 { timeout = 0; }
        }
        // back in time to trim the heap (heapIdleLook): within HEAP_TRIM_NS
        // while it keeps pages for reuse, which then go back as it has
        // waited a whole period (findWork, heapTrim), and every second for
        // blocks other workers free into its pages meanwhile. Its heap
        // stays its own in here: pollWait readies tasks, which allocates.
        if w[0].idleSince == 0 { w[0].idleSince = nowNanos(); }
        let look = heapIdleLook();
        if look > 0 && (timeout < 0 || timeout > look) { timeout = look; }
        core.atomicStore(mem.addr(s[0].pollUntil), next);
        // sockets made ready put their fibers on this worker's queue
        if timeout != 0 { core.atomicStore(mem.addr(s[0].pollBlocked), 1); }
        pollWait(timeout);
        core.atomicStore(mem.addr(s[0].pollBlocked), 0);
        core.atomicAdd(mem.addr(s[0].nidle), -1);
        pollerLeft();
        // tasks still wait and nobody polls now: a monitor in its long sleep
        // would not look for up to 10 ms. Not when the poll only timed out
        // for a timer (as an idle server's do, many times a second): the
        // worker runs it and is back in the poller in microseconds.
        if core.atomicLoad(mem.addr(s[0].monLong)) != 0 && core.atomicLoad(mem.addr(s[0].ioWaiters)) > 0 {
            let found = rqLen(w) > 0 || core.atomicLoad(mem.addr(w[0].runnext)) != 0 || core.atomicLoad(mem.addr(s[0].gLen)) > 0;
            if found || next == 0 || nowNanos() < next {
                syncLock(s[0].mon);
                syncNotify(s[0].mon);
                syncUnlock(s[0].mon);
            }
        }
        if rqLen(w) > 0 || core.atomicLoad(mem.addr(s[0].gLen)) > 0 { wakeWorker(); }
        return false;
    }
    if w[0].idleSince == 0 { w[0].idleSince = nowNanos(); }
    // back within HEAP_TRIM_NS to trim again when the heap keeps pages for
    // reuse: they go back once it has waited that long (heapIdleLook)
    let hl = heapIdleLook();
    let look = hl > 0 && hl < RT_IDLE_LOOK_NS ? hl : RT_IDLE_LOOK_NS;
    // while it waits, the monitor or a thread that needs memory may trim
    // its heap; nothing here allocates or frees until heapBusy
    heapIdle();
    syncLock(s[0].idle);
    core.atomicAdd(mem.addr(s[0].nidle), 1);
    s[0].sleepers += 1;
    var waited = 0;
    // wakeWorker wakes it for work; the timeout is a look around now and then,
    // which an idle program pays for each idle worker
    while s[0].wakes == 0 && waited < 1 {
        if core.atomicLoad(mem.addr(s[0].gLen)) > 0 { break; }
        syncWaitFor(s[0].idle, look);
        waited += 1;
    }
    s[0].sleepers -= 1;
    var retire = false;
    if s[0].wakes > 0 {
        s[0].wakes -= 1;
        // woken by wakeWorker, which counted this worker as spinning
        w[0].spinning = 1;
    } else if waited > 0 && mayRetire(w) {
        // counted under the idle lock, so two idle workers cannot both
        // take the last surplus slot; before nidle drops, so activeWorkers
        // never counts it as running meanwhile
        core.atomicAdd(mem.addr(s[0].nretired), 1);
        retire = true;
    }
    // with sleepers, under the lock: see wakeWorker
    core.atomicAdd(mem.addr(s[0].nidle), -1);
    syncUnlock(s[0].idle);
    heapBusy();
    retire
}

// mayRetire reports whether idle w may end its thread: it has run nothing
// for RT_RETIRE_NS, holds no work and no blocking() count, and enough
// workers stay for every core without it. Workers past the core count come
// from blocking() calls and monitor hand-offs, and each idle one costs a
// thread and its look around; newWorker starts one again when needed.
fn mayRetire(*Worker w) : bool unsafe {
    let s = sched();
    if w[0].spinning != 0 || core.atomicLoad(mem.addr(w[0].handoff)) != 0 { return false; }
    if rqLen(w) > 0 || core.atomicLoad(mem.addr(w[0].runnext)) != 0 { return false; }
    if nowNanos() - w[0].idleSince < RT_RETIRE_NS { return false; }
    let live = core.atomicLoad(mem.addr(s[0].nworkers)) - core.atomicLoad(mem.addr(s[0].nretired)) - core.atomicLoad(mem.addr(s[0].nblocked));
    live > s[0].target
}

// ---------------------------------------------------------------- fibers

const RT_CACHE = 32; // idle fibers a worker keeps for itself

fn fiberGet() : *Fiber unsafe {
    let s = sched();
    let w = curWorker();
    if !mem.isNull(w) && !mem.isNull(w[0].cache) {
        let c = w[0].cache;
        w[0].cache = c[0].link;
        w[0].ncache -= 1;
        c[0].link = mem.null<Fiber>();
        return c;
    }
    spinLock(mem.addr(s[0].poolLock));
    var f = s[0].pool;
    if !mem.isNull(f) {
        s[0].pool = f[0].link;
        s[0].npool -= 1;
        spinUnlock(mem.addr(s[0].poolLock));
        f[0].link = mem.null<Fiber>();
        return f;
    }
    f = s[0].cold;
    if !mem.isNull(f) {
        s[0].cold = f[0].link;
        s[0].ncold -= 1;
        spinUnlock(mem.addr(s[0].poolLock));
        f[0].link = mem.null<Fiber>();
        return f;
    }
    spinUnlock(mem.addr(s[0].poolLock));
    let n = mem.cast<Fiber>(calloc(1, mem.size<Fiber>()));
    ctxFiberInit(n);
    core.atomicAdd(mem.addr(s[0].nfibers), 1);
    // onto the list of every fiber, which the monitor walks (fibersTrim)
    loop {
        let head = core.atomicLoad(mem.addr(s[0].fibers));
        n[0].all = bitsFiber(head);
        if core.atomicCas(mem.addr(s[0].fibers), head, fiberBits(n)) { break; }
    }
    n
}

// fiberRelease pools a fiber whose task finished (on its worker, after it
// switched away). The monitor gives back the pages of idle fibers past
// RT_FREE_STACKS (poolTrim), off the workers' path.
fn fiberRelease(*Fiber f) unsafe {
    let s = sched();
    // pooled from now: fibersTrim may give back its stack once it has
    // stayed so; task last, which the monitor reads to know it is pooled
    f[0].trimmed = 0;
    f[0].idleGen = core.atomicLoad(mem.addr(s[0].trimGen));
    fiberTaskSet(f, mem.null<TaskBlock>());
    let w = curWorker();
    if w[0].ncache < RT_CACHE {
        f[0].link = w[0].cache;
        w[0].cache = f;
        w[0].ncache += 1;
        return;
    }
    spinLock(mem.addr(s[0].poolLock));
    f[0].link = s[0].pool;
    s[0].pool = f;
    s[0].npool += 1;
    spinUnlock(mem.addr(s[0].poolLock));
}

// poolTrim gives back the stack pages of up to 512 of the least recently
// used idle fibers past RT_FREE_STACKS; they move to the cold list.
fn poolTrim() unsafe {
    let s = sched();
    if s[0].npool <= RT_FREE_STACKS { return; }
    spinLock(mem.addr(s[0].poolLock));
    var keep = s[0].pool;
    var i = 1;
    while i < RT_FREE_STACKS && !mem.isNull(keep) {
        keep = keep[0].link;
        i += 1;
    }
    if mem.isNull(keep) || mem.isNull(keep[0].link) {
        spinUnlock(mem.addr(s[0].poolLock));
        return;
    }
    // the oldest are at the end: skip to the last 512
    var cut = keep;
    var n = s[0].npool - RT_FREE_STACKS;
    while n > 512 {
        cut = cut[0].link;
        n -= 1;
    }
    let first = cut[0].link;
    cut[0].link = mem.null<Fiber>();
    s[0].npool -= n;
    let moved = n;
    spinUnlock(mem.addr(s[0].poolLock));
    var f = first;
    var last = first;
    while !mem.isNull(f) {
        ctxFiberCool(f);
        last = f;
        f = f[0].link;
    }
    spinLock(mem.addr(s[0].poolLock));
    last[0].link = s[0].cold;
    s[0].cold = first;
    s[0].ncold += moved;
    spinUnlock(mem.addr(s[0].poolLock));
}

// ---------------------------------------------------------------- figures

// Figures on the scheduler for std.os.schedStats: counters kept where
// workers start and retire, fibers are made, pooled and given their
// stacks, read with a load each (and one per worker for the fibers each
// keeps for itself), so they are a moment's view, not a consistent one.

// rtWorkers is how many worker threads run (blocked ones included,
// retired ones not).
fn rtWorkers() : int unsafe {
    let s = sched();
    core.atomicLoad(mem.addr(s[0].nworkers)) - core.atomicLoad(mem.addr(s[0].nretired))
}

// rtFibers is how many fibers were made: each is a task's stack and
// registers, kept for the next task when its own finishes.
fn rtFibers() : int unsafe { core.atomicLoad(mem.addr(sched()[0].nfibers)) }

// rtFibersPooled is how many fibers wait for a task: in the shared pool
// (with their stacks or, past RT_FREE_STACKS, without) and in the
// workers' own caches.
fn rtFibersPooled() : int unsafe {
    let s = sched();
    if core.atomicLoad(mem.addr(s[0].started)) != 2 { return 0; }
    var n = core.atomicLoad(mem.addr(s[0].npool)) + core.atomicLoad(mem.addr(s[0].ncold));
    let nw = core.atomicLoad(mem.addr(s[0].nworkers));
    var i = 0;
    while i < nw {
        let w = workerAt(i);
        if !mem.isNull(w) { n += core.atomicLoad(mem.addr(w[0].ncache)); }
        i += 1;
    }
    n
}

// rtStacksWarm is how many fibers' stacks hold memory: those started and
// not given back since (poolTrim gives back the pages of the pool's
// oldest past RT_FREE_STACKS).
fn rtStacksWarm() : int unsafe { core.atomicLoad(mem.addr(sched()[0].nwarm)) }

// rtStackBytesReserved is the address space reserved for fibers' stacks
// (ctxStacksReserved: Linux and macOS map them in slabs and keep them;
// Windows reserves RT_STACK with each OS fiber).
fn rtStackBytesReserved() : int unsafe { ctxStacksReserved() }

// rtStackBytesCommitted is the memory fibers' stacks hold, as measured
// when each was last trimmed (fiberMeasured: the pages resident on Linux
// and macOS, the pages in the working set on Windows), and RT_STACK_WARM for a
// stack started since and not measured yet.
fn rtStackBytesCommitted() : int unsafe { core.atomicLoad(mem.addr(sched()[0].stackCommitted)) }

// rtStackBytesTrimmed is how many bytes of stack pages fibersTrim has
// given back so far.
fn rtStackBytesTrimmed() : int unsafe { core.atomicLoad(mem.addr(sched()[0].stackTrimmed)) }

// rtStackHighest is the deepest any fiber's stack has been seen to go, in
// bytes, and rtStackDepths(k) how many fibers' deepest falls in bucket k:
// up to 16 KiB for 0, then up to twice the bucket before (32, 64, 128,
// 256 and 512 KiB), 1 MiB for 6. A stack is measured when it is trimmed,
// so a fiber that never parks or pools for long is not counted.
fn rtStackHighest() : int unsafe { core.atomicLoad(mem.addr(sched()[0].stackHigh)) }

fn rtStackDepths(int k) : int unsafe { core.atomicLoad(mem.addr(sched()[0].stackDepths[k])) }

// rtStackDeepest is the n fibers whose stacks have been seen to go
// deepest: (bytes, the code address of the spawn site of the task that
// went so deep, whether the fiber runs a task now), deepest first.
fn rtStackDeepest(int n) : List<(int, int, bool)> unsafe {
    var List<(int, int, bool)> all = List<(int, int, bool)>();
    var f = bitsFiber(core.atomicLoad(mem.addr(sched()[0].fibers)));
    while !mem.isNull(f) {
        if f[0].high > 0 { ref all.push((f[0].high, f[0].highRun, !mem.isNull(fiberTask(f)))); }
        f = f[0].all;
    }
    let sorted = all.sortBy((a, b) => a.0 > b.0);
    var List<(int, int, bool)> out = List<(int, int, bool)>();
    for x in sorted {
        if out.len() >= n { break; }
        ref out.push(x);
    }
    out
}

// fnCode is the code address of a function value (its first word; the
// second is what a lambda captured). For a task, the spawn site's thunk.
fn fnCode(fn(*u8) run) : int unsafe {
    var r = run;
    mem.cast<int>(mem.addr(r))[0]
}

// ---------------------------------------------------------------- trimming

// A fiber's stack keeps every page its tasks ever touched: one that went
// deep once (a handshake, a parse, a big frame) holds those pages for good,
// parked or pooled. So the monitor, every RT_TRIM_NS, gives back the
// stack pages of fibers that have stayed parked or pooled through
// RT_TRIM_AGE of its looks and have not been trimmed since they last ran,
// below where each switched out (less RT_TRIM_MARGIN): ctxFiberTrim,
// madvise (MADV_GIVE_BACK) on Linux and macOS, DiscardVirtualMemory on
// Windows (guard page and commit left as they are). A fiber that parks and
// wakes often, or a pool in use, is not touched: they would fault the
// pages back.
//
// Why it is safe. A stack grows down, and a fiber that switched out is
// stopped inside ctxSwitchOut, which noted its frame's address (sp)
// before switching: what it will use when it resumes is that frame and the
// frames above it, its callers'. Nothing lives below: those are frames of
// calls that returned, and signal handlers run on the stack of whatever
// thread they interrupt, which is never a switched-out fiber's. The 16 KiB
// margin covers the switch's own frames (the ctxSwap, _setjmp or
// SwitchToFiber below sp) many times over. Pages given back read as zero
// (Linux; macOS may keep them), as a fresh stack's do, so the unguarded
// stacks' overflow check, which expects zeros at the bottom, still holds.
// And the pages must not be given back while the fiber runs: the monitor
// sets trimming before it looks whether the fiber is parked (its word
// PARKED) or pooled (no task), and runFiber looks at trimming before it
// switches to a fiber. A waker claims a parked fiber (PARKED to WOKEN) and
// taskSpawn gives a pooled one its task before either is queued, so if
// the monitor saw it parked or pooled after setting trimming, the worker
// that later takes it waits for the trim (both sides are sequentially
// consistent atomics); if it saw it otherwise, it leaves it alone.
fn fibersTrim() unsafe {
    let s = sched();
    let gen = core.atomicAdd(mem.addr(s[0].trimGen), 1) + 1;
    var f = bitsFiber(core.atomicLoad(mem.addr(s[0].fibers)));
    while !mem.isNull(f) {
        if f[0].trimmed == 0 && gen - f[0].idleGen >= RT_TRIM_AGE && fiberIdle(f) && core.atomicCas(mem.addr(f[0].trimming), 0, 1) {
            if fiberIdle(f) && f[0].trimmed == 0 {
                ctxFiberTrim(f);
                f[0].trimmed = 1;
            }
            core.atomicStore(mem.addr(f[0].trimming), 0);
        }
        f = f[0].all;
    }
}

// fiberIdle reports whether f is switched out for now: pooled (no task)
// or parked. Only with f's trimming set is that sure to last.
fn fiberIdle(*Fiber f) : bool unsafe {
    mem.isNull(fiberTask(f)) || (core.atomicLoad(mem.addr(f[0].word)) & 3) == FS_PARKED
}

// fiberTask and fiberTaskSet read and write f's task atomically, as the
// monitor reads it to know whether f is pooled (fibersTrim).
fn fiberTask(*Fiber f) : *TaskBlock unsafe { mem.cast<TaskBlock>(bitsPtr(core.atomicLoad(mem.cast<int>(mem.addr(f[0].task))))) }

fn fiberTaskSet(*Fiber f, *TaskBlock t) unsafe { core.atomicStore(mem.cast<int>(mem.addr(f[0].task)), ptrBits(mem.cast<u8>(t))); }

// fiberMeasured records what ctxFiberTrim found of f's stack: resident
// bytes it still holds, depth the deepest it has gone since it was last
// measured, trimmed the bytes it gave back.
fn fiberMeasured(*Fiber f, int resident, int depth, int trimmed) unsafe {
    let s = sched();
    core.atomicAdd(mem.addr(s[0].stackCommitted), resident - f[0].resident);
    f[0].resident = resident;
    if trimmed > 0 { core.atomicAdd(mem.addr(s[0].stackTrimmed), trimmed); }
    if depth <= f[0].high { return; }
    let b = stackBucket(depth);
    if f[0].high == 0 {
        core.atomicAdd(mem.addr(s[0].stackDepths[b]), 1);
    } else {
        let a = stackBucket(f[0].high);
        if a != b {
            core.atomicAdd(mem.addr(s[0].stackDepths[a]), -1);
            core.atomicAdd(mem.addr(s[0].stackDepths[b]), 1);
        }
    }
    f[0].high = depth;
    f[0].highRun = f[0].lastRun;
    loop {
        let m = core.atomicLoad(mem.addr(s[0].stackHigh));
        if depth <= m || core.atomicCas(mem.addr(s[0].stackHigh), m, depth) { break; }
    }
}

// stackWarmed and stackCooled keep stackCommitted as stacks start (an
// estimate until measured) and are given back whole.
fn stackWarmed(*Fiber f, int bytes) unsafe {
    core.atomicAdd(mem.addr(sched()[0].stackCommitted), bytes - f[0].resident);
    f[0].resident = bytes;
}

fn stackCooled(*Fiber f) unsafe {
    core.atomicAdd(mem.addr(sched()[0].stackCommitted), 0 - f[0].resident);
    f[0].resident = 0;
}

fn stackBucket(int depth) : int {
    var k = 0;
    var lim = 16384;
    while depth > lim && k < RT_DEPTHS - 1 {
        lim = lim * 2;
        k += 1;
    }
    k
}

// fiberMain is where every fiber starts: it runs tasks until the process
// ends, going back to the pool between them.
fn fiberMain() unsafe {
    loop {
        let f = curFiber();
        let t = f[0].task;
        f[0].lastRun = fnCode(t[0].run);
        taskRun(t);
        let w = curWorker();
        w[0].after = AFTER_EXIT;
        ctxSwitchOut(w, f);
    }
}

// ---------------------------------------------------------------- parking

// Parker is one wait: a fiber's (f and the generation it waits as) or,
// off the scheduler, a thread's (sync and signaled). A Waiter puts a
// Parker in a WaitQ; several Waiters may share one Parker (waiting for
// the first of several things).
struct Parker {
    *Fiber f;
    int gen;
    Sync sync;
    int signaled;
    int reason;
}

struct Waiter {
    *Parker p;
    *Waiter next;
    *Waiter prev;
    int linked;
}

struct WaitQ {
    *Waiter head;
    *Waiter tail;
}

fn waitqPush(*WaitQ q, *Waiter w) unsafe {
    w[0].next = mem.null<Waiter>();
    w[0].prev = q[0].tail;
    if mem.isNull(q[0].tail) { q[0].head = w; } else { q[0].tail[0].next = w; }
    q[0].tail = w;
    w[0].linked = 1;
}

fn waitqUnlink(*WaitQ q, *Waiter w) unsafe {
    if mem.isNull(w[0].prev) { q[0].head = w[0].next; } else { w[0].prev[0].next = w[0].next; }
    if mem.isNull(w[0].next) { q[0].tail = w[0].prev; } else { w[0].next[0].prev = w[0].prev; }
}

fn waitqRemove(*WaitQ q, *Waiter w) unsafe {
    if core.atomicLoad(mem.addr(w[0].linked)) == 0 { return; }
    waitqUnlink(q, w);
    core.atomicStore(mem.addr(w[0].linked), 0);
}

// waitqWakeOne wakes the first waiter that is still waiting; false if
// there was none. The caller holds the queue's lock.
fn waitqWakeOne(*WaitQ q, int reason) : bool unsafe {
    while !mem.isNull(q[0].head) {
        let w = q[0].head;
        waitqUnlink(q, w);
        let woke = parkerWake(w[0].p, reason);
        core.atomicStore(mem.addr(w[0].linked), 0);
        if woke { return true; }
    }
    false
}

fn waitqWakeAll(*WaitQ q, int reason) unsafe {
    while !mem.isNull(q[0].head) {
        let w = q[0].head;
        waitqUnlink(q, w);
        parkerWake(w[0].p, reason);
        core.atomicStore(mem.addr(w[0].linked), 0);
    }
}

// waitqWakeAllAway is waitqWakeAll for a waker that goes on running (a
// connection's reader, which reads the next packet): the woken tasks are
// queued for any worker, so another one takes them now, instead of
// waiting in the waker's runnext until the waker parks.
fn waitqWakeAllAway(*WaitQ q, int reason) unsafe {
    while !mem.isNull(q[0].head) {
        let w = q[0].head;
        waitqUnlink(q, w);
        parkerWakeAs(w[0].p, reason, false);
        core.atomicStore(mem.addr(w[0].linked), 0);
    }
}

// ParkSyncs keeps the Syncs of finished thread waits for the next ones:
// a thread off the scheduler (main, say) waiting on a channel would
// otherwise allocate and initialise a mutex and a condition per wait.
struct ParkSyncs {
    int lock;
    int n;
    [64]int mu;
    [64]int cv;
}

fn parkSyncGet() : Sync unsafe {
    let ps = core.static<ParkSyncs>("rt.parkSyncs");
    spinLock(mem.addr(ps[0].lock));
    if ps[0].n > 0 {
        ps[0].n -= 1;
        let s = Sync { mu: bitsPtr(ps[0].mu[ps[0].n]), cv: bitsPtr(ps[0].cv[ps[0].n]) };
        spinUnlock(mem.addr(ps[0].lock));
        return s;
    }
    spinUnlock(mem.addr(ps[0].lock));
    syncNew()
}

// parkSyncPut takes back a Sync no one waits on or holds any more.
fn parkSyncPut(Sync s) unsafe {
    let ps = core.static<ParkSyncs>("rt.parkSyncs");
    spinLock(mem.addr(ps[0].lock));
    if ps[0].n < 64 {
        ps[0].mu[ps[0].n] = ptrBits(s.mu);
        ps[0].cv[ps[0].n] = ptrBits(s.cv);
        ps[0].n += 1;
        spinUnlock(mem.addr(ps[0].lock));
        return;
    }
    spinUnlock(mem.addr(ps[0].lock));
    syncFree(s);
}

// parkerInit readies p for one wait by the caller. Call it with the lock
// of every queue p will join held, right before parkerWait.
fn parkerInit(*Parker p) unsafe {
    let f = curFiber();
    p[0].f = f;
    p[0].signaled = 0;
    p[0].reason = WAKE_OK;
    if !mem.isNull(f) {
        let gen = (core.atomicLoad(mem.addr(f[0].word)) >> 4) + 1;
        p[0].gen = gen;
        core.atomicStore(mem.addr(f[0].word), (gen << 4) | FS_WAITING);
    } else {
        p[0].sync = parkSyncGet();
    }
}

// parkerWait waits until p is woken, until deadline (a nowNanos time, 0
// for none) or, for a task and when cancellable, until it is cancelled.
// lock (may be null) is held on entry and released once the waiter can be
// woken. Returns why it woke (WAKE_*). The caller then takes its Waiters
// out of their queues (those still linked) and calls parkerDone.
fn parkerWait(*Parker p, *int lock, int deadline, bool cancellable) : int unsafe {
    let f = p[0].f;
    if mem.isNull(f) {
        // a thread spins a little before it sleeps: a wake that comes
        // soon (a task finishing, a channel's other side) then costs
        // neither side a futex call
        if !mem.isNull(lock) { spinUnlock(lock); }
        let spinUntil = nowNanos() + RT_THREAD_SPIN_NS;
        var n = 0;
        while core.atomicLoad(mem.addr(p[0].signaled)) == 0 {
            n += 1;
            if n & 63 == 0 && nowNanos() >= spinUntil { break; }
        }
        // asleep (main awaiting its tasks, say): the monitor may trim its
        // heap meanwhile, and drain it once the wait lasts (heapMonitor);
        // nothing here allocates or frees until heapBusy
        let sleeps = core.atomicLoad(mem.addr(p[0].signaled)) == 0;
        if sleeps { heapIdle(); }
        syncLock(p[0].sync);
        while p[0].signaled == 0 {
            if deadline != 0 {
                let left = deadline - nowNanos();
                if left <= 0 {
                    p[0].signaled = 1;
                    p[0].reason = WAKE_TIMEOUT;
                    break;
                }
                syncWaitFor(p[0].sync, left < 50000000 ? left : 50000000);
            } else {
                syncWait(p[0].sync);
            }
        }
        let r = p[0].reason;
        syncUnlock(p[0].sync);
        if sleeps { heapBusy(); }
        return r;
    }
    // a cancel that came before WAITING was visible
    if cancellable && taskCancelled() {
        let word = core.atomicLoad(mem.addr(f[0].word));
        if word & 3 == FS_WAITING && core.atomicCas(mem.addr(f[0].word), word, (word & -16) | (WAKE_CANCEL << 2) | FS_WOKEN) {
            if !mem.isNull(lock) { spinUnlock(lock); }
            core.atomicStore(mem.addr(f[0].word), word & -16);
            return WAKE_CANCEL;
        }
    }
    var slot = -1;
    if deadline != 0 { timerAdd(deadline, f, p[0].gen, mem.addr(slot)); }
    let w = curWorker();
    w[0].after = AFTER_PARK;
    w[0].afterLock = lock;
    ctxSwitchOut(w, f);
    // resumed, perhaps on another worker
    if deadline != 0 { timerDel(mem.addr(slot)); }
    let word = core.atomicLoad(mem.addr(f[0].word));
    core.atomicStore(mem.addr(f[0].word), word & -16);
    (word >> 2) & 3
}

// parkerDone ends a wait once p is in no queue any more.
fn parkerDone(*Parker p) unsafe {
    if mem.isNull(p[0].f) { parkSyncPut(p[0].sync); }
}

// parkerAbandon ends a wait that parkerInit began but that did not park
// (its Waiters, if any, already out of their queues).
fn parkerAbandon(*Parker p) unsafe {
    let f = p[0].f;
    if mem.isNull(f) {
        parkSyncPut(p[0].sync);
        return;
    }
    core.atomicStore(mem.addr(f[0].word), p[0].gen << 4);
}

// parkerWake wakes p for reason; false if it was woken already (or is
// not waiting any more).
fn parkerWake(*Parker p, int reason) : bool unsafe { parkerWakeAs(p, reason, reason == WAKE_OK) }

// parkerWakeAs is parkerWake choosing whether a woken task runs next on
// the waker's worker (next) or goes to its queue for any worker.
fn parkerWakeAs(*Parker p, int reason, bool next) : bool unsafe {
    let f = p[0].f;
    if mem.isNull(f) {
        syncLock(p[0].sync);
        let first = p[0].signaled == 0;
        if first {
            p[0].signaled = 1;
            p[0].reason = reason;
            syncNotify(p[0].sync);
        }
        syncUnlock(p[0].sync);
        return first;
    }
    fiberWakeAs(f, p[0].gen, reason, next)
}

// fiberWake wakes f if it still waits as generation gen.
fn fiberWake(*Fiber f, int gen, int reason) : bool unsafe { fiberWakeAs(f, gen, reason, reason == WAKE_OK) }

fn fiberWakeAs(*Fiber f, int gen, int reason, bool next) : bool unsafe {
    loop {
        let word = core.atomicLoad(mem.addr(f[0].word));
        let st = word & 3;
        if word >> 4 != gen || (st != FS_WAITING && st != FS_PARKED) { return false; }
        if core.atomicCas(mem.addr(f[0].word), word, (gen << 4) | (reason << 2) | FS_WOKEN) {
            if st == FS_PARKED { ready(f, next); }
            return true;
        }
    }
}

// fiberInterrupt wakes f from whatever it waits for, as cancelled.
fn fiberInterrupt(*Fiber f) unsafe {
    let word = core.atomicLoad(mem.addr(f[0].word));
    let st = word & 3;
    if st == FS_WAITING || st == FS_PARKED { fiberWake(f, word >> 4, WAKE_CANCEL); }
}

// yield lets other tasks run before the caller continues.
fn yield() unsafe {
    let f = curFiber();
    if mem.isNull(f) {
        sysYield();
        return;
    }
    let w = curWorker();
    w[0].after = AFTER_YIELD;
    ctxSwitchOut(w, f);
}

// yieldIfLong yields when the calling task has run for RT_COOP_NS since its
// worker switched to it, for a loop that may never wait: a connection's
// reader, or a server answering requests a client pipelines, finds its
// next input ready every time. Without it such a task kept its thread
// until the monitor took it for blocked and started a thread for the
// work queued behind it (#591). One clock read; call it once per message.
fn yieldIfLong() unsafe {
    let w = curWorker();
    if mem.isNull(w) || mem.isNull(w[0].cur) { return; }
    let t = core.atomicLoad(mem.addr(w[0].tick));
    let now = nowNanos();
    if w[0].coopTick != t {
        // the first look since the worker switched to this task
        w[0].coopTick = t;
        w[0].coopSince = now;
        return;
    }
    if now - w[0].coopSince >= RT_COOP_NS { yield(); }
}

// ---------------------------------------------------------------- timers

fn timerSwap(*Sched s, int i, int j) unsafe {
    let a = s[0].tWhen[i];
    s[0].tWhen[i] = s[0].tWhen[j];
    s[0].tWhen[j] = a;
    let b = s[0].tFiber[i];
    s[0].tFiber[i] = s[0].tFiber[j];
    s[0].tFiber[j] = b;
    let c = s[0].tGen[i];
    s[0].tGen[i] = s[0].tGen[j];
    s[0].tGen[j] = c;
    let d = s[0].tSlot[i];
    s[0].tSlot[i] = s[0].tSlot[j];
    s[0].tSlot[j] = d;
    mem.cast<int>(bitsPtr(s[0].tSlot[i]))[0] = i;
    mem.cast<int>(bitsPtr(s[0].tSlot[j]))[0] = j;
}

fn timerUp(*Sched s, int i0) unsafe {
    var i = i0;
    while i > 0 {
        let p = (i - 1) / 2;
        if s[0].tWhen[p] <= s[0].tWhen[i] { return; }
        timerSwap(s, i, p);
        i = p;
    }
}

fn timerDown(*Sched s, int i0) unsafe {
    var i = i0;
    loop {
        let l = 2 * i + 1;
        if l >= s[0].tLen { return; }
        var m = l;
        if l + 1 < s[0].tLen && s[0].tWhen[l + 1] < s[0].tWhen[l] { m = l + 1; }
        if s[0].tWhen[i] <= s[0].tWhen[m] { return; }
        timerSwap(s, i, m);
        i = m;
    }
}

fn timerNextUpdate(*Sched s) unsafe {
    core.atomicStore(mem.addr(s[0].tNext), s[0].tLen > 0 ? s[0].tWhen[0] : 0);
}

// timerAdd wakes (f, gen) with WAKE_TIMEOUT at when; slot keeps the
// entry's heap index for timerDel (-1 once it has fired).
fn timerAdd(int when, *Fiber f, int gen, *int slot) unsafe {
    let s = sched();
    spinLock(mem.addr(s[0].tlock));
    if s[0].tLen == s[0].tCap {
        let nc = s[0].tCap * 2;
        s[0].tWhen = mem.cast<int>(realloc(mem.cast<u8>(s[0].tWhen), nc * 8));
        s[0].tFiber = mem.cast<int>(realloc(mem.cast<u8>(s[0].tFiber), nc * 8));
        s[0].tGen = mem.cast<int>(realloc(mem.cast<u8>(s[0].tGen), nc * 8));
        s[0].tSlot = mem.cast<int>(realloc(mem.cast<u8>(s[0].tSlot), nc * 8));
        s[0].tCap = nc;
    }
    let i = s[0].tLen;
    s[0].tLen = i + 1;
    s[0].tWhen[i] = when;
    s[0].tFiber[i] = fiberBits(f);
    s[0].tGen[i] = gen;
    s[0].tSlot[i] = ptrBits(mem.cast<u8>(slot));
    slot[0] = i;
    timerUp(s, i);
    let first = s[0].tWhen[0] == when;
    timerNextUpdate(s);
    spinUnlock(mem.addr(s[0].tlock));
    // the poller sleeps until the earliest timer: wake it for an earlier one
    if first && core.atomicLoad(mem.addr(s[0].polling)) != 0 {
        let until = core.atomicLoad(mem.addr(s[0].pollUntil));
        if until == 0 || when < until { pollWake(); }
    } else if first && core.atomicLoad(mem.addr(s[0].monDeep)) != 0 {
        // nobody in the poller fires it: the monitor does, once awake
        monitorWake();
    }
}

fn timerRemoveAt(*Sched s, int i) unsafe {
    let last = s[0].tLen - 1;
    if i != last { timerSwap(s, i, last); }
    mem.cast<int>(bitsPtr(s[0].tSlot[last]))[0] = -1;
    s[0].tLen = last;
    if i != last {
        timerDown(s, i);
        timerUp(s, i);
    }
}

fn timerDel(*int slot) unsafe {
    if slot[0] < 0 { return; }
    let s = sched();
    spinLock(mem.addr(s[0].tlock));
    if slot[0] >= 0 { timerRemoveAt(s, slot[0]); }
    timerNextUpdate(s);
    spinUnlock(mem.addr(s[0].tlock));
}

// runTimers fires the timers that are due.
fn runTimers() unsafe {
    let s = sched();
    let next = core.atomicLoad(mem.addr(s[0].tNext));
    if next == 0 { return; }
    let now = nowNanos();
    if next > now { return; }
    var [32]int fs;
    var [32]int gens;
    loop {
        var n = 0;
        spinLock(mem.addr(s[0].tlock));
        while n < 32 && s[0].tLen > 0 && s[0].tWhen[0] <= now {
            fs[n] = s[0].tFiber[0];
            gens[n] = s[0].tGen[0];
            timerRemoveAt(s, 0);
            n += 1;
        }
        timerNextUpdate(s);
        spinUnlock(mem.addr(s[0].tlock));
        var i = 0;
        while i < n {
            fiberWake(bitsFiber(fs[i]), gens[i], WAKE_TIMEOUT);
            i += 1;
        }
        if n < 32 { return; }
    }
}

// ---------------------------------------------------------------- monitor

// monitorMain fires timers when every worker is busy, and hands off the
// work queued behind a task that has held its thread for RT_HANDOFF_NS.
// While nothing runs it sleeps (monitorDeep): an idle program's monitor
// woke every 10 ms, a hundred wakes a second for nothing.
fn monitorMain(*u8 arg) : *u8 unsafe {
    let s = sched();
    var delay = 1000000;
    var fastUntil = 0;
    var vacDelay = RT_POLL_STALE_NS;
    var raw = false;
    var deep = false;
    loop {
        if deep {
            monitorDeep(s);
        } else if raw {
            sleepRaw(delay);
        } else {
            // a long sleep that a worker leaving the poller cuts short (see
            // idleWait); a vacancy that began since the last look ends it now
            syncLock(s[0].mon);
            core.atomicStore(mem.addr(s[0].monLong), 1);
            if core.atomicLoad(mem.addr(s[0].polling)) != 0 || core.atomicLoad(mem.addr(s[0].ioWaiters)) == 0 { syncWaitFor(s[0].mon, delay); }
            core.atomicStore(mem.addr(s[0].monLong), 0);
            syncUnlock(s[0].mon);
        }
        let now = nowNanos();
        var busy = false;
        var running = false;
        if core.atomicLoad(mem.addr(s[0].polling)) == 0 { runTimers(); }
        // tasks wait for descriptors and no worker is in the poller (each
        // is running a task, or asleep after finding the poller taken by
        // one that has since left it): look for ready ones here, so their
        // tasks reach the global queue, and look again soon
        let vacant = core.atomicLoad(mem.addr(s[0].polling)) == 0 && core.atomicLoad(mem.addr(s[0].ioWaiters)) > 0;
        var polled = false;
        var found = false;
        var woke = false;
        if vacant && now - core.atomicLoad(mem.addr(s[0].lastPoll)) >= RT_POLL_STALE_NS && monitorWakePoller(s) {
            // a sleeping worker takes the poller, and waits there with no
            // limit: the monitor would look every RT_VACANT_MAX_NS for as
            // long as the vacancy lasted. A worker that found the poller
            // taken by the monitor's own look sleeps up to RT_IDLE_LOOK_NS,
            // and with every worker asleep so, an idle program looked about
            // a hundred times a second (#887)
            woke = true;
        } else if vacant && now - core.atomicLoad(mem.addr(s[0].lastPoll)) >= RT_POLL_STALE_NS && core.atomicCas(mem.addr(s[0].polling), 0, 1) {
            // what it readies goes to the global queue (no worker here)
            let before = core.atomicLoad(mem.addr(s[0].gLen));
            pollWait(0);
            pollerLeft();
            polled = true;
            found = core.atomicLoad(mem.addr(s[0].gLen)) > before;
        }
        let n = core.atomicLoad(mem.addr(s[0].nworkers));
        // work queued anywhere, a handed-off worker's queue included: a
        // worker that took over from one steals only half its queue, so
        // the rest would wait for that worker's task unless a busy worker
        // is handed off again (#360)
        var queued = -1;
        var i = 0;
        while i < n {
            let w = workerAt(i);
            if !mem.isNull(w) {
                let t = core.atomicLoad(mem.addr(w[0].tick));
                // a handed-off fiber holds its thread without the monitor
                if !mem.isNull(w[0].cur) && core.atomicLoad(mem.addr(w[0].handoff)) == 0 { running = true; }
                if t != w[0].seenTick || mem.isNull(w[0].cur) {
                    w[0].seenTick = t;
                    w[0].tickAt = now;
                } else if now - w[0].tickAt >= RT_HANDOFF_NS && core.atomicLoad(mem.addr(w[0].handoff)) == 0 {
                    busy = true;
                    if queued < 0 { queued = core.atomicLoad(mem.addr(s[0].gLen)) > 0 || anyQueued() ? 1 : 0; }
                    if rqLen(w) > 0 || core.atomicLoad(mem.addr(w[0].runnext)) != 0 || queued == 1 {
                        if core.atomicCas(mem.addr(w[0].handoff), 0, 2) {
                            core.atomicAdd(mem.addr(s[0].nblocked), 1);
                            wakeWorker();
                        }
                    }
                }
            }
            i += 1;
        }
        poolTrim();
        if now - s[0].trimAt >= RT_TRIM_NS {
            s[0].trimAt = now;
            fibersTrim();
        }
        heapMonitor(now);
        // a poll that found work: keep looking often for a while, as
        // vacancies come in runs under load and each long sleep cut short
        // costs a wake. Polls that find nothing back off to
        // RT_VACANT_MAX_NS: a worker busy with one long task kept the
        // monitor polling every 100 us, at thousands of wakes a second.
        if found {
            fastUntil = now + RT_HANDOFF_NS;
            vacDelay = RT_POLL_STALE_NS;
        } else if polled {
            vacDelay = min(vacDelay * 2, RT_VACANT_MAX_NS);
        } else if woke {
            // soon back, to poll if the worker woken has not taken over
            vacDelay = RT_POLL_STALE_NS;
        } else if !vacant {
            vacDelay = RT_POLL_STALE_NS;
        }
        raw = now < fastUntil || vacant;
        delay = now < fastUntil ? RT_POLL_STALE_NS : (vacant ? vacDelay : (busy ? 1000000 : 10000000));
        // nothing for the monitor to watch but timers no worker in the
        // poller will fire: no fiber runs or waits for a thread
        deep = !raw && !running && core.atomicLoad(mem.addr(s[0].gLen)) == 0;
    }
}

// monitorWakePoller wakes a sleeping worker to take the vacant poller, when
// one sleeps unwoken and one more may run (a surplus worker would go back
// to sleep without polling); false when there is none to wake, and the
// monitor looks itself
fn monitorWakePoller(*Sched s) : bool unsafe {
    if core.atomicLoad(mem.addr(s[0].nspinning)) != 0 { return false; }
    if activeWorkers() >= s[0].target { return false; }
    syncLock(s[0].idle);
    let asleep = s[0].sleepers > s[0].wakes;
    syncUnlock(s[0].idle);
    if !asleep { return false; }
    wakeWorker();
    true
}

// monitorDeep sleeps through a quiet spell, until a fiber runs
// (monitorWake), a worker leaving the poller wakes it (idleWait), a timer
// is due with nobody in the poller, or RT_QUIET_NS passes for the trims.
fn monitorDeep(*Sched s) unsafe {
    syncLock(s[0].mon);
    core.atomicStore(mem.addr(s[0].monDeep), 1);
    var wait = RT_QUIET_NS;
    let next = core.atomicLoad(mem.addr(s[0].tNext));
    if next != 0 && core.atomicLoad(mem.addr(s[0].polling)) == 0 { wait = min(wait, max(next - nowNanos(), 0)); }
    // a fiber that began after the last look saw monDeep 0 and woke nobody
    if wait > 0 && !monitorStirred(s) {
        core.atomicStore(mem.addr(s[0].monLong), 1);
        syncWaitFor(s[0].mon, wait);
        core.atomicStore(mem.addr(s[0].monLong), 0);
    }
    core.atomicStore(mem.addr(s[0].monDeep), 0);
    syncUnlock(s[0].mon);
}

// monitorStirred reports work queued, or a fiber run since the monitor's
// last look (its tick moved past seenTick).
fn monitorStirred(*Sched s) : bool unsafe {
    if core.atomicLoad(mem.addr(s[0].gLen)) > 0 { return true; }
    let n = core.atomicLoad(mem.addr(s[0].nworkers));
    var i = 0;
    while i < n {
        let w = workerAt(i);
        if !mem.isNull(w) && core.atomicLoad(mem.addr(w[0].tick)) != w[0].seenTick { return true; }
        i += 1;
    }
    false
}

// monitorWake ends the monitor's quiet spell (runFiber), once.
fn monitorWake() unsafe {
    let s = sched();
    if !core.atomicCas(mem.addr(s[0].monDeep), 1, 0) { return; }
    syncLock(s[0].mon);
    syncNotify(s[0].mon);
    syncUnlock(s[0].mon);
}

// blocking runs f, which blocks its thread (a blocking C call, a long
// computation), and first lets another thread take over this one's other
// work. Outside a task it just runs f.
fn blocking<T>(fn() : T f) : T unsafe {
    let w = curWorker();
    if mem.isNull(w) || mem.isNull(w[0].cur) { return f(); }
    let s = sched();
    var mine = false;
    if core.atomicCas(mem.addr(w[0].handoff), 0, 1) {
        mine = true;
        core.atomicAdd(mem.addr(s[0].nblocked), 1);
        wakeWorker();
    }
    // a defer rather than a local holding f's result, so T may be void
    defer {
        // the task may have moved threads while f ran; leave the count
        // on the worker that took it
        if mine && core.atomicCas(mem.addr(w[0].handoff), 1, 0) { core.atomicAdd(mem.addr(s[0].nblocked), -1); }
    }
    f()
}

// ---------------------------------------------------------------- sockets

// PollDesc is the poller's record for one file descriptor or socket:
// readiness seen while no task waited, and the tasks waiting.
struct PollDesc {
    int lock;
    int fd;
    int registered;
    int rready;
    int wready;
    int rseq;       // readiness reports so far (ioSeq), reading and writing
    int wseq;
    WaitQ rq;
    WaitQ wq;
    *PollDesc link;
    PollOs os;
}

// PollTable maps descriptors to PollDescs (open addressing on fd).
struct PollTable {
    int lock;
    *int keys;   // fd + 1, 0 empty
    *int vals;
    int cap;
    int len;
    *PollDesc free;
}

fn pollTable() : *PollTable unsafe { core.static<PollTable>("rt.polltab") }

fn pdHash(int fd, int cap) : int { ((fd >> 2) * 2654435761) & (cap - 1) }

fn pdFind(*PollTable t, int fd) : int unsafe {
    if t[0].cap == 0 { return -1; }
    var i = pdHash(fd, t[0].cap);
    loop {
        let k = t[0].keys[i];
        if k == 0 { return -1; }
        if k == fd + 1 { return i; }
        i = (i + 1) & (t[0].cap - 1);
    }
}

fn pdInsert(*PollTable t, int fd, *PollDesc pd) unsafe {
    if (t[0].len + 1) * 2 > t[0].cap {
        let oldK = t[0].keys;
        let oldV = t[0].vals;
        let oldC = t[0].cap;
        let nc = oldC == 0 ? 64 : oldC * 2;
        t[0].keys = mem.cast<int>(calloc(nc, 8));
        t[0].vals = mem.cast<int>(calloc(nc, 8));
        t[0].cap = nc;
        t[0].len = 0;
        var i = 0;
        while i < oldC {
            if oldK[i] > 0 { pdInsert(t, oldK[i] - 1, mem.cast<PollDesc>(bitsPtr(oldV[i]))); }
            i += 1;
        }
        if oldC > 0 {
            free(mem.cast<u8>(oldK));
            free(mem.cast<u8>(oldV));
        }
    }
    var i = pdHash(fd, t[0].cap);
    while t[0].keys[i] != 0 { i = (i + 1) & (t[0].cap - 1); }
    t[0].keys[i] = fd + 1;
    t[0].vals[i] = ptrBits(mem.cast<u8>(pd));
    t[0].len += 1;
}

// pdRemoveAt empties slot i and moves the later entries of its probe run
// back over the gap, so no run is broken and no slot stays marked as
// deleted. pdFind stops only at an empty slot: with deleted markers, a
// table that had seen enough distinct descriptors (Windows hands out new
// SOCKET values where Unix reuses the lowest fd) had no empty slot left,
// and looking up a new descriptor spun forever under the table's lock
// (#408).
fn pdRemoveAt(*PollTable t, int i) unsafe {
    let mask = t[0].cap - 1;
    var hole = i;
    var j = i;
    loop {
        j = (j + 1) & mask;
        let k = t[0].keys[j];
        if k == 0 { break; }
        // the entry at j may fill the hole when the hole lies on its
        // probe path, between its home slot and j
        if ((j - pdHash(k - 1, t[0].cap)) & mask) >= ((j - hole) & mask) {
            t[0].keys[hole] = k;
            t[0].vals[hole] = t[0].vals[j];
            hole = j;
        }
    }
    t[0].keys[hole] = 0;
    t[0].vals[hole] = 0;
    t[0].len -= 1;
}

// pdGet returns fd's PollDesc, registering fd with the poller the first
// time; null if the poller refuses it (not a pollable descriptor).
fn pdGet(int fd) : *PollDesc unsafe {
    let t = pollTable();
    spinLock(mem.addr(t[0].lock));
    let i = pdFind(t, fd);
    if i >= 0 {
        let pd = mem.cast<PollDesc>(bitsPtr(t[0].vals[i]));
        spinUnlock(mem.addr(t[0].lock));
        return pd;
    }
    var pd = t[0].free;
    if mem.isNull(pd) {
        pd = mem.cast<PollDesc>(calloc(1, mem.size<PollDesc>()));
    } else {
        t[0].free = pd[0].link;
    }
    pd[0].fd = fd;
    pd[0].rready = 0;
    pd[0].wready = 0;
    pd[0].link = mem.null<PollDesc>();
    if !pollRegister(pd) {
        pd[0].link = t[0].free;
        t[0].free = pd;
        spinUnlock(mem.addr(t[0].lock));
        return mem.null<PollDesc>();
    }
    pd[0].registered = 1;
    pdInsert(t, fd, pd);
    spinUnlock(mem.addr(t[0].lock));
    pd
}

// pollClose forgets fd before it is closed: tasks waiting on it wake with
// an error. Call it before closing any descriptor a task may have waited on.
fn pollClose(int fd) unsafe {
    if core.atomicLoad(mem.addr(sched()[0].started)) != 2 { return; }
    let t = pollTable();
    spinLock(mem.addr(t[0].lock));
    let i = pdFind(t, fd);
    if i < 0 {
        spinUnlock(mem.addr(t[0].lock));
        return;
    }
    let pd = mem.cast<PollDesc>(bitsPtr(t[0].vals[i]));
    pdRemoveAt(t, i);
    spinLock(mem.addr(pd[0].lock));
    pollDeregister(pd);
    pd[0].registered = 0;
    waitqWakeAll(mem.addr(pd[0].rq), WAKE_CLOSED);
    waitqWakeAll(mem.addr(pd[0].wq), WAKE_CLOSED);
    spinUnlock(mem.addr(pd[0].lock));
    pd[0].link = t[0].free;
    t[0].free = pd;
    spinUnlock(mem.addr(t[0].lock));
}

// pollNotify records readiness the poller reported for pd and wakes its
// waiters (onto the polling worker's queue).
fn pollNotify(*PollDesc pd, bool r, bool w) unsafe {
    spinLock(mem.addr(pd[0].lock));
    if r { core.atomicAdd(mem.addr(pd[0].rseq), 1); }
    if w { core.atomicAdd(mem.addr(pd[0].wseq), 1); }
    if r && !waitqWakeOne(mem.addr(pd[0].rq), WAKE_OK) { pd[0].rready = 1; }
    if w && !waitqWakeOne(mem.addr(pd[0].wq), WAKE_OK) { pd[0].wready = 1; }
    // more readers: let them all retry (accept loops on one listener)
    if r { waitqWakeAll(mem.addr(pd[0].rq), WAKE_OK); }
    spinUnlock(mem.addr(pd[0].lock));
}

// waitIo waits, as a task, until fd is readable (write false) or writable,
// until deadline (0: none). Returns WAKE_OK, WAKE_TIMEOUT, WAKE_CANCEL,
// WAKE_CLOSED, or -1 when fd cannot be polled (the caller polls itself).
fn waitIo(int fd, bool write, int deadline) : int unsafe { waitIoUnless(fd, write, deadline, mem.null<int>()) }

// waitIoUnless is waitIo that also returns WAKE_CLOSED once bit 0 of
// *closing is set (unless closing is null). An owner that sets the bit
// and then calls pollClose(fd) wakes every waiter, even one that had not
// yet started to wait.
fn waitIoUnless(int fd, bool write, int deadline, *int closing) : int unsafe {
    let pd = pdGet(fd);
    if mem.isNull(pd) { return -1; }
    // a readiness edge seen while nobody waited may be stale (the data
    // was read since), and the caller may hold a blocking descriptor:
    // drop it and ask the descriptor itself
    spinLock(mem.addr(pd[0].lock));
    if write { pd[0].wready = 0; } else { pd[0].rready = 0; }
    spinUnlock(mem.addr(pd[0].lock));
    if pollNow(fd, write) { return WAKE_OK; }
    // an edge from here on is new: it is taken below or wakes the waiter
    spinLock(mem.addr(pd[0].lock));
    if write && pd[0].wready != 0 {
        pd[0].wready = 0;
        spinUnlock(mem.addr(pd[0].lock));
        return WAKE_OK;
    }
    if !write && pd[0].rready != 0 {
        pd[0].rready = 0;
        spinUnlock(mem.addr(pd[0].lock));
        return WAKE_OK;
    }
    if pd[0].registered == 0 || (!mem.isNull(closing) && (core.atomicLoad(closing) & 1) != 0) {
        spinUnlock(mem.addr(pd[0].lock));
        return WAKE_CLOSED;
    }
    var Parker p;
    var Waiter wt;
    wt.p = mem.addr(p);
    parkerInit(mem.addr(p));
    let q = write ? mem.addr(pd[0].wq) : mem.addr(pd[0].rq);
    waitqPush(q, mem.addr(wt));
    pollArm(pd, write);
    let iw = mem.addr(sched()[0].ioWaiters);
    core.atomicAdd(iw, 1);
    let r = parkerWait(mem.addr(p), mem.addr(pd[0].lock), deadline, true);
    core.atomicAdd(iw, -1);
    if core.atomicLoad(mem.addr(wt.linked)) != 0 {
        spinLock(mem.addr(pd[0].lock));
        waitqRemove(q, mem.addr(wt));
        spinUnlock(mem.addr(pd[0].lock));
    }
    parkerDone(mem.addr(p));
    r
}

// ioDesc returns a handle on fd's poller record for ioSeq and waitIoSeq,
// registering fd the first time; 0 when fd cannot be polled or the
// caller is not a task (it waits with waitIo or by itself then). The
// handle is good until fd is closed.
fn ioDesc(int fd) : int unsafe {
    if !inTask() { return 0; }
    ptrBits(mem.cast<u8>(pdGet(fd)))
}

// ioSeq reads the count of readiness reports for reading (write false)
// or writing on the descriptor of handle d. A caller reads it before it
// tries a non-blocking call; when the call would block, waitIoSeq with
// that count returns at once if a report came since (the edge-triggered
// pollers report every arrival; Windows' answers each wait from the
// descriptor's state), without the poller table's lock either way.
fn ioSeq(int d, bool write) : int unsafe {
    let pd = mem.cast<PollDesc>(bitsPtr(d));
    core.atomicLoad(write ? mem.addr(pd[0].wseq) : mem.addr(pd[0].rseq))
}

// waitIoSeq is waitIoUnless for a descriptor whose ioSeq was seq before
// its last call would have blocked: it returns WAKE_OK at once when a
// report came since, and otherwise waits as waitIoUnless does (a report
// that came after the look at the descriptor wakes it: pollNotify takes
// the record's lock).
fn waitIoSeq(int d, bool write, int seq, int deadline, *int closing) : int unsafe {
    let pd = mem.cast<PollDesc>(bitsPtr(d));
    spinLock(mem.addr(pd[0].lock));
    // closing first: after pollClose the handle's record may serve
    // another descriptor
    if pd[0].registered == 0 || (!mem.isNull(closing) && (core.atomicLoad(closing) & 1) != 0) {
        spinUnlock(mem.addr(pd[0].lock));
        return WAKE_CLOSED;
    }
    let now = write ? pd[0].wseq : pd[0].rseq;
    if now != seq {
        if write { pd[0].wready = 0; } else { pd[0].rready = 0; }
        spinUnlock(mem.addr(pd[0].lock));
        return WAKE_OK;
    }
    if write { pd[0].wready = 0; } else { pd[0].rready = 0; }
    let fd = pd[0].fd;
    // the poller may hold an event it has not reported yet (no worker is
    // in it): one look at the descriptor saves parking for it. A worker
    // blocked in the poller reports every event as it comes, so then the
    // look (a system call) is skipped.
    spinUnlock(mem.addr(pd[0].lock));
    if core.atomicLoad(mem.addr(sched()[0].pollBlocked)) == 0 && pollNow(fd, write) { return WAKE_OK; }
    spinLock(mem.addr(pd[0].lock));
    if pd[0].registered == 0 || (!mem.isNull(closing) && (core.atomicLoad(closing) & 1) != 0) {
        spinUnlock(mem.addr(pd[0].lock));
        return WAKE_CLOSED;
    }
    if (write ? pd[0].wseq : pd[0].rseq) != seq {
        spinUnlock(mem.addr(pd[0].lock));
        return WAKE_OK;
    }
    var Parker p;
    var Waiter wt;
    wt.p = mem.addr(p);
    parkerInit(mem.addr(p));
    let q = write ? mem.addr(pd[0].wq) : mem.addr(pd[0].rq);
    waitqPush(q, mem.addr(wt));
    pollArm(pd, write);
    let iw = mem.addr(sched()[0].ioWaiters);
    core.atomicAdd(iw, 1);
    let r = parkerWait(mem.addr(p), mem.addr(pd[0].lock), deadline, true);
    core.atomicAdd(iw, -1);
    if core.atomicLoad(mem.addr(wt.linked)) != 0 {
        spinLock(mem.addr(pd[0].lock));
        waitqRemove(q, mem.addr(wt));
        spinUnlock(mem.addr(pd[0].lock));
    }
    parkerDone(mem.addr(p));
    r
}

// pollReadyNow returns a fiber made ready by sockets, without waiting,
// unless another worker is in the poller.
fn pollReadyNow(*Worker w) : *Fiber unsafe {
    let s = sched();
    if core.atomicLoad(mem.addr(sched()[0].started)) != 2 { return mem.null<Fiber>(); }
    if !core.atomicCas(mem.addr(s[0].polling), 0, 1) { return mem.null<Fiber>(); }
    pollWait(0);
    pollerLeft();
    rqGet(w)
}

// scratch64k is a 64 KiB buffer that belongs to the calling worker thread,
// for a call that fills and empties it without yielding (std.net receives
// a datagram into it, then copies it out); null outside a worker. It needs
// no atomic operation, where a buffer per socket would.
fn scratch64k() : *u8 unsafe {
    let w = curWorker();
    if mem.isNull(w) { return mem.null<u8>(); }
    if mem.isNull(w[0].scratch) { w[0].scratch = malloc(65536); }
    w[0].scratch
}

// pollerLeft ends a visit to the poller (the monitor polls once nobody
// has for RT_POLL_STALE_NS while tasks wait).
fn pollerLeft() unsafe {
    let s = sched();
    core.atomicStore(mem.addr(s[0].lastPoll), nowNanos());
    core.atomicStore(mem.addr(s[0].polling), 0);
}
