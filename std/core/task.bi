// Concurrency runtime: the job pool behind `parallel for`, tasks behind
// `spawn`/`await` (run by the scheduler in sched.bi), and the shared-state
// types Atomic, Mutex and Chan, whose waits park a task instead of its
// thread. Everything here is ordinary Bismuth over the OS's threads: the
// per-OS pieces (Sync's lock and condition variable, clocks, sleeping,
// starting threads and the thread-local slot) are in sys_unix.bi and
// sys_windows.bi.

// ---------------------------------------------------------------- sync

// Sync is a mutex + condition variable pair on the heap.
struct Sync {
    *u8 mu;
    *u8 cv;
}

// sleep pauses the current task. In a cancelled task it unwinds the task
// instead (see taskUnwind); false then, where the unwinding does not
// reach (cleanup code, a thread).
fn sleep(Duration d) : bool unsafe {
    let end = nowNanos() + d.nanos;
    if inTask() {
        if taskCancelled() {
            taskUnwind();
            return false;
        }
        if d.nanos <= 0 { return true; }
        var Parker p;
        parkerInit(mem.addr(p));
        let r = parkerWait(mem.addr(p), mem.null<int>(), end, true);
        parkerDone(mem.addr(p));
        if r == WAKE_CANCEL {
            taskUnwind();
            return false;
        }
        return true;
    }
    // outside a task nothing cancels it: second-long slices (each OS's
    // limit is far above), not the 10 ms ones that woke an idle thread
    loop {
        let left = end - nowNanos();
        if left <= 0 { return true; }
        sleepRaw(left < 1000000000 ? left : 1000000000);
    }
}

// ---------------------------------------------------------------- job pool

struct Pool {
    Sync sync;       // workers wait here for a ticket
    Sync fin;        // the calling thread waits here for the last job
    int workers;
    bool started;
    int busy;
    // workers still to join the current job, guarded by sync: a worker
    // that wakes takes one, so a job of n parts wakes at most n - 1 of
    // them, and the caller takes back those not taken when it is done
    int tickets;
    // current job
    fn(int, int, int) job;
    int n;
    int chunk;
    int njobs;
    int next;
    int done;
    int active;      // workers that claimed a part and are still in poolRun
    int spinning;    // workers in poolSpin, looking for the next ticket
}

// a worker that ran a part looks this long for the next job before it
// sleeps, so a run of parallel fors close together (a frame's passes)
// does not wait for a thread to wake each time
const POOL_SPIN_NS = 50000;

fn pool() : *Pool unsafe { core.static<Pool>("rt.pool") }

// workerCount is how many threads the task scheduler and the parallel-for
// pool each start: the count given to os.setWorkers, else the
// BISMUTH_WORKERS environment variable, else one per core. Each worker
// keeps its own allocator heap, so a mostly idle server on a many-core
// host saves memory by asking for fewer.
fn workerCount() : int unsafe {
    let set = core.atomicLoad(core.static<int>("rt.workerCap"));
    if set > 0 { return set; }
    let e = getenv("BISMUTH_WORKERS".cstr());
    if !mem.isNull(e) {
        let n = strtoll(e, mem.null<u8>(), 10);
        if n > 0 { return n; }
    }
    cpuCount()
}

// setWorkers sets workerCount for the scheduler and the parallel-for
// pool; false when n < 1 or either has already started (the first spawn,
// await or parallel for starts them), when it changes nothing.
fn setWorkers(int n) : bool unsafe {
    if n < 1 { return false; }
    if core.atomicLoad(mem.addr(sched()[0].started)) != 0 || pool()[0].started { return false; }
    core.atomicStore(core.static<int>("rt.workerCap"), n);
    true
}

fn poolStart(*Pool p) unsafe {
    p[0].sync = syncNew();
    p[0].fin = syncNew();
    p[0].workers = workerCount();
    if p[0].workers > 64 { p[0].workers = 64; }
    var i = 1;
    while i < p[0].workers {
        threadStart(0, mem.cast<u8>(p));
        i += 1;
    }
    p[0].started = true;
}

fn poolWorker(*u8 arg) : *u8 unsafe {
    let p = mem.cast<Pool>(arg);
    var ran = false;
    loop {
        // trims at most every HEAP_TRIM_NS / 2, also for a worker that
        // always finds the next job while it spins and so never idles
        heapTrim(0);
        if ran { poolSpin(p); }
        var idle = false;
        syncLock(p[0].sync);
        var j = 0;
        loop {
            if p[0].tickets > 0 {
                // claim a part before joining, so the caller never waits
                // for a worker that has none
                j = core.atomicAdd(mem.addr(p[0].next), 1);
                if j < p[0].njobs { break; }
                // every part already taken: the rest of the tickets are no use
                core.atomicStore(mem.addr(p[0].tickets), 0);
                continue;
            }
            if !idle {
                // while it waits, other threads may give back its heap's
                // free pages
                syncUnlock(p[0].sync);
                heapTrim(0);
                heapIdle();
                idle = true;
                syncLock(p[0].sync);
                continue;
            }
            syncWait(p[0].sync);
        }
        core.atomicStore(mem.addr(p[0].tickets), p[0].tickets - 1);
        core.atomicAdd(mem.addr(p[0].active), 1);
        syncUnlock(p[0].sync);
        if idle { heapBusy(); }
        poolPart(p, j);
        poolRun(p);
        core.atomicAdd(mem.addr(p[0].active), -1);
        ran = true;
    }
}

// poolSpin looks for a ticket for up to POOL_SPIN_NS, yielding the core
// now and then; the caller of parallelFor wakes no sleeper for a ticket a
// spinning worker can take.
fn poolSpin(*Pool p) unsafe {
    core.atomicAdd(mem.addr(p[0].spinning), 1);
    let until = nowNanos() + POOL_SPIN_NS;
    var n = 0;
    while core.atomicLoad(mem.addr(p[0].tickets)) == 0 {
        n += 1;
        if n & 63 == 0 {
            if nowNanos() >= until { break; }
            sysYield();
        }
    }
    core.atomicAdd(mem.addr(p[0].spinning), -1);
}

// poolRun runs parts of the current job until none is left.
fn poolRun(*Pool p) unsafe {
    loop {
        let j = core.atomicAdd(mem.addr(p[0].next), 1);
        if j >= p[0].njobs { return; }
        poolPart(p, j);
    }
}

// poolPart runs part j of the current job; the one that finishes the last
// part wakes the caller.
fn poolPart(*Pool p, int j) unsafe {
    let lo = j * p[0].chunk;
    var hi = lo + p[0].chunk;
    if hi > p[0].n { hi = p[0].n; }
    p[0].job(lo, hi, j);
    if core.atomicAdd(mem.addr(p[0].done), 1) + 1 == p[0].njobs {
        syncLock(p[0].fin);
        syncNotify(p[0].fin);
        syncUnlock(p[0].fin);
    }
}

// chunkSize picks the default work split: about 4 jobs per core.
fn chunkSize(int n, int chunk) : int {
    if chunk > 0 { return chunk; }
    let w = unsafe { pool()[0].started ? pool()[0].workers : workerCount() };
    var c = (n + w * 4 - 1) / (w * 4);
    c < 1 ? 1 : c
}

// parJobs is the number of jobs parallelFor will run for (n, chunk).
fn parJobs(int n, int chunk) : int {
    if n <= 0 { return 0; }
    let c = chunkSize(n, chunk);
    (n + c - 1) / c
}

// parallelFor runs job(lo, hi, jobIndex) over [0, n) on the shared pool.
fn parallelFor(int n, int chunk, fn(int, int, int) job) unsafe {
    if n <= 0 { return; }
    let c = chunkSize(n, chunk);
    let njobs = (n + c - 1) / c;
    let p = pool();
    // run inline when there is one job, or when already inside a parallel for
    if njobs == 1 || !core.atomicCas(mem.addr(p[0].busy), 0, 1) {
        var j = 0;
        while j < njobs {
            let lo = j * c;
            var hi = lo + c;
            if hi > n { hi = n; }
            job(lo, hi, j);
            j += 1;
        }
        return;
    }
    if !p[0].started { poolStart(p); }
    // the caller runs parts too, so one worker per part beyond the first
    var wake = njobs - 1;
    if wake > p[0].workers - 1 { wake = p[0].workers - 1; }
    syncLock(p[0].sync);
    p[0].job = job;
    p[0].n = n;
    p[0].chunk = c;
    p[0].njobs = njobs;
    core.atomicStore(mem.addr(p[0].next), 0);
    core.atomicStore(mem.addr(p[0].done), 0);
    core.atomicStore(mem.addr(p[0].tickets), wake);
    // spinning workers see the tickets themselves; wake sleepers for the rest
    var i = core.atomicLoad(mem.addr(p[0].spinning));
    while i < wake {
        syncNotifyOne(p[0].sync);
        i += 1;
    }
    syncUnlock(p[0].sync);
    poolRun(p);
    if core.atomicLoad(mem.addr(p[0].done)) < njobs {
        syncLock(p[0].fin);
        while core.atomicLoad(mem.addr(p[0].done)) < njobs {
            syncWait(p[0].fin);
        }
        syncUnlock(p[0].fin);
    }
    // take back the tickets no worker took: a worker that wakes late goes
    // back to sleep without touching this job
    syncLock(p[0].sync);
    core.atomicStore(mem.addr(p[0].tickets), 0);
    syncUnlock(p[0].sync);
    // let the workers that ran a part leave poolRun before the next job is
    // published (they have none left to run)
    while core.atomicLoad(mem.addr(p[0].active)) > 0 { sysYield(); }
    core.atomicStore(mem.addr(p[0].busy), 0);
}

fn tileSizes(int w, int h, int tw, int th) : (int, int) {
    if tw > 0 && th > 0 { return (tw, th); }
    // default: full-width row bands, ~4 per core
    (w, chunkSize(h, 0))
}

fn parJobs2(int w, int h, int tw, int th) : int {
    if w <= 0 || h <= 0 { return 0; }
    let (a, b) = tileSizes(w, h, tw, th);
    ((w + a - 1) / a) * ((h + b - 1) / b)
}

// parallelFor2 runs job(x0, x1, y0, y1, jobIndex) over tiles of [0,w)x[0,h).
fn parallelFor2(int w, int h, int tw, int th, fn(int, int, int, int, int) job) {
    if w <= 0 || h <= 0 { return; }
    let (a, b) = tileSizes(w, h, tw, th);
    let cols = (w + a - 1) / a;
    let rows = (h + b - 1) / b;
    parallelFor(cols * rows, 1, (int lo, int hi, int j) => {
        var t = lo;
        while t < hi {
            let cx = t % cols;
            let cy = t / cols;
            let x0 = cx * a;
            let y0 = cy * b;
            let x1 = x0 + a > w ? w : x0 + a;
            let y1 = y0 + b > h ? h : y0 + b;
            job(x0, x1, y0, y1, t);
            t += 1;
        }
    });
}

// ---------------------------------------------------------------- tasks

struct TaskBlock {
    int handles;     // Task<T> values referring to this block
    int refs;        // handles + the running fiber
    int state;       // 0 running, 1 finished (atomic; set under lock)
    int cancelled;   // atomic
    int unwind;      // UNWIND_*: the task's own state, read and written only by it
    int unwound;     // it ended by unwinding (set before state is 1): no result
    int detached;    // atomic: runs on when its handles are gone
    int recover;     // catchPanics: a panic ends the task, not the program
    fn(*u8, str) panicHook; // panicHookSet: runs on the task's stack before a panic ends it
    *u8 panicArg;    // panicHook's argument; null: none
    *u8 trap;        // panicTrap: the innermost PanicTrap set on this task; null: none
    str panicMsg;    // set when it ended in a panic
    int lock;        // spin lock: state and waiters
    WaitQ waiters;   // tasks and threads awaiting it
    *Fiber fiber;    // the fiber running it while state is 0
    fn(*u8) run;
    fn(*u8) dropResult;
    *u8 result;
    int resultSize;
}

fn currentTask() : *TaskBlock unsafe {
    let f = curFiber();
    if mem.isNull(f) { return mem.null<TaskBlock>(); }
    f[0].task
}

// taskCancelled reports whether the current task has been asked to stop.
fn taskCancelled() : bool unsafe {
    let t = currentTask();
    !mem.isNull(t) && core.atomicLoad(mem.addr(t[0].cancelled)) != 0
}

// ---------------------------------------------------------------- unwinding
//
// A cancelled task unwinds at its next wait: the wait (sleep, await, a
// channel's send or recv, std.sync's waits) calls taskUnwind and returns
// its cancelled result, and bic follows every call that may leave the task
// unwinding with a check (lstmt.unwindCheck): when it finds the task
// unwinding, the calling function runs the defers and drops of every scope
// it is in, as `?` would, and returns a zeroed result to its own caller,
// which checks in turn, up to the task's entry. The check is a load of
// rt.unwinding, the number of tasks unwinding now, and only when that is
// not zero a call of taskUnwindEnter. A function whose body is unsafe gets
// no checks: it runs to its end, and its caller checks after it.
//
// While a function's cleanup runs, the task is UNWIND_CLEANUP: checks do
// not fire, so the defers, drops and whatever they call run to their ends,
// and waits there return their cancelled results at once without
// unwinding. taskUnwindLeave makes it UNWIND_ACTIVE again for the return.

const UNWIND_NO = 0;
const UNWIND_ACTIVE = 1;
const UNWIND_CLEANUP = 2;

fn unwindCount() : *int unsafe { core.static<int>("rt.unwinding") }

// taskUnwind starts unwinding the current task if it was cancelled and is
// not unwinding already. bic treats every function that may call it as
// one that may return with its task unwinding (@unwinds).
@unwinds
fn taskUnwind() unsafe {
    let t = currentTask();
    if mem.isNull(t) || t[0].unwind != UNWIND_NO || core.atomicLoad(mem.addr(t[0].cancelled)) == 0 { return; }
    t[0].unwind = UNWIND_ACTIVE;
    core.atomicAdd(unwindCount(), 1);
}

// taskUnwindEnter is the slow half of the check bic places after a call:
// true when the current task is unwinding, which it then marks as running
// the caller's cleanup.
fn taskUnwindEnter() : bool unsafe {
    let t = currentTask();
    if mem.isNull(t) || t[0].unwind != UNWIND_ACTIVE { return false; }
    t[0].unwind = UNWIND_CLEANUP;
    core.atomicAdd(unwindCount(), -1);
    true
}

// taskUnwindLeave ends a function's cleanup: the task unwinds on into the
// caller.
fn taskUnwindLeave() unsafe {
    let t = currentTask();
    if mem.isNull(t) || t[0].unwind != UNWIND_CLEANUP { return; }
    t[0].unwind = UNWIND_ACTIVE;
    core.atomicAdd(unwindCount(), 1);
}

// taskUnwinding reports whether the current task is unwinding (or running
// cleanup on the way).
fn taskUnwinding() : bool unsafe {
    let t = currentTask();
    !mem.isNull(t) && t[0].unwind != UNWIND_NO
}

fn taskSpawn(fn(*u8) run, int resultSize, fn(*u8) dropResult) : *u8 unsafe {
    schedStart();
    // before the first task exists: taskPanicExit looks for a task that
    // catches the panic only once this is set
    core.static<int>("rt.tasks")[0] = 1;
    let t = mem.alloc<TaskBlock>(1);
    mem.write(t, 0, TaskBlock {
        handles: 1, refs: 2, state: 0, cancelled: 0, unwind: UNWIND_NO, unwound: 0, detached: 0, recover: 0, panicHook: noPanicHook, panicArg: mem.null<u8>(), trap: mem.null<u8>(), panicMsg: "", lock: 0,
        waiters: WaitQ { head: mem.null<Waiter>(), tail: mem.null<Waiter>() },
        fiber: mem.null<Fiber>(), run: run, dropResult: dropResult,
        result: malloc(resultSize > 0 ? resultSize : 1), resultSize: resultSize,
    });
    let f = fiberGet();
    // atomic: the monitor reads it to know the fiber is pooled (fibersTrim)
    fiberTaskSet(f, t);
    t[0].fiber = f;
    ready(f, false);
    mem.cast<u8>(t)
}

// taskRun runs t on the current fiber, then wakes whoever awaits it.
fn taskRun(*TaskBlock t) unsafe {
    t[0].run(t[0].result);
    // unwound: the result is the zeroed one its entry returned
    if t[0].unwind != UNWIND_NO { t[0].unwound = 1; }
    taskFinish(t);
}

fn taskFinish(*TaskBlock t) unsafe {
    if t[0].unwind == UNWIND_ACTIVE { core.atomicAdd(unwindCount(), -1); }
    t[0].unwind = UNWIND_NO;
    spinLock(mem.addr(t[0].lock));
    core.atomicStore(mem.addr(t[0].state), 1);
    t[0].fiber = mem.null<Fiber>();
    waitqWakeAll(mem.addr(t[0].waiters), WAKE_OK);
    spinUnlock(mem.addr(t[0].lock));
    taskUnref(t);
}

// catchPanics makes a panic in the current task end only the task,
// without printing it: the task finishes at once (its pending defers and drops do not run, and
// locks it holds stay held), Task.panicked reports the message, and
// awaiting it panics the awaiting task in turn. panicHookSet is its form
// for a task that answers the panic itself, as std's http server does.
fn catchPanics() unsafe {
    let t = currentTask();
    if !mem.isNull(t) { t[0].recover = 1; }
}

fn noPanicHook(*u8 arg, str msg) {}

// panicHookSet makes a panic in the current task call hook(arg, msg) on
// the task's own stack, above the panicking frames (which stay as they
// are while it runs, so arg may point into them), and then end only the
// task, as catchPanics does. It returns the task's earlier catchPanics
// state for panicHookClear; outside a task it does nothing. A server
// answers a request whose handler panicked this way, on the connection's
// task, without a task of its own for each request.
fn panicHookSet(fn(*u8, str) hook, *u8 arg) : bool unsafe {
    let t = currentTask();
    if mem.isNull(t) { return false; }
    let was = t[0].recover != 0;
    t[0].panicHook = hook;
    t[0].panicArg = arg;
    t[0].recover = 1;
    was
}

// panicHookClear undoes panicHookSet, given what it returned.
fn panicHookClear(bool recover) unsafe {
    let t = currentTask();
    if mem.isNull(t) { return; }
    t[0].panicArg = mem.null<u8>();
    t[0].recover = recover ? 1 : 0;
}

// ---------------------------------------------------------------- panic traps

// A PanicTrap is one panicTrap call's record, in its frame: the registers
// to resume with (trapCapture's, aligned in ctxBuf for Windows' CONTEXT),
// the trap it hides, and the message a panic leaves in it.
struct PanicTrap {
    *u8 prev;
    *u8 ctx;
    int sprung;
    str msg;
    [RT_TRAPBUF]u8 ctxBuf;
}

// trapThreadCell holds the thread-local key of the traps set outside a
// task: [0] the key + 1 (0 until made), [1] the lock that makes it once.
fn trapThreadCell() : *int unsafe { mem.cast<int>(core.static<[2]int>("rt.trapkey")) }

fn trapThreadKey() : int unsafe {
    let c = trapThreadCell();
    let k = core.atomicLoad(c);
    if k != 0 { return k - 1; }
    spinLock(mem.addr(c[1]));
    if c[0] == 0 { core.atomicStore(c, trapKeyNew() + 1); }
    spinUnlock(mem.addr(c[1]));
    c[0] - 1
}

// trapTop is the innermost trap of the running task, or of this thread
// outside a task. A task's traps are its own: it may park inside one and
// resume on another worker, whose thread's traps are not its.
fn trapTop() : *PanicTrap unsafe {
    let t = currentTask();
    if !mem.isNull(t) { return mem.cast<PanicTrap>(t[0].trap); }
    let c = trapThreadCell();
    if core.atomicLoad(c) == 0 { return mem.null<PanicTrap>(); }
    mem.cast<PanicTrap>(trapKeyGet(c[0] - 1))
}

fn trapSetTop(*PanicTrap p) unsafe {
    let t = currentTask();
    if !mem.isNull(t) {
        t[0].trap = mem.cast<u8>(p);
        return;
    }
    trapKeySet(trapThreadKey(), mem.cast<u8>(p));
}

// panicTrap runs body and returns null when it returns, or the message of
// a panic in it: the panic jumps back here instead of ending the program
// (or the task), from as deep as it happened, also from a library that
// forwards its panics here (panicForward). Like catchPanics, it abandons
// the frames between: their pending defers and drops do not run (what they
// owned leaks) and locks they hold stay held, so state they were changing
// may be half changed. It costs a few thread-local reads and writes and a
// register save; panicTrapped lets code that may already run under a trap
// skip setting its own. Traps nest: a panic goes to the innermost one,
// which is gone once it caught one.
@noinline
fn panicTrap(fn() body) : str? unsafe {
    var PanicTrap t;
    let tp = mem.addr(t);
    // the context's alignment (16), which a frame's slot may not have
    let at = core.bitcast<int>(mem.addr(t.ctxBuf[0]));
    tp[0].ctx = core.bitcast<*u8>((at + 15) & -16);
    tp[0].prev = mem.cast<u8>(trapTop());
    tp[0].sprung = 0;
    trapSetTop(tp);
    trapCapture(tp[0].ctx);
    // read through the record: a jump back resumes here with the registers
    // as they were at the capture
    if tp[0].sprung == 0 {
        body();
        trapSetTop(mem.cast<PanicTrap>(tp[0].prev));
        return null;
    }
    tp[0].msg
}

// panicTrapped reports whether a panic here would go to a panicTrap: one
// is set on this task, or on this thread outside a task.
fn panicTrapped() : bool unsafe { !mem.isNull(trapTop()) }

// trapJump takes a panic to the innermost trap, if any (it returns when
// there is none). The trap is gone once it caught it, so a panic after it
// goes to the next one out.
@nounwind
fn trapJump(str msg) unsafe {
    let tp = trapTop();
    if mem.isNull(tp) { return; }
    trapSetTop(mem.cast<PanicTrap>(tp[0].prev));
    tp[0].msg = msg;
    tp[0].sprung = 1;
    trapResume(tp[0].ctx);
}

// panicForward hands this image's panics that nothing here catches (no
// trap, no task catching them) to hook, with the message's bytes, before
// they end the program: a library's hook is a host's export c fn that
// panics with the text, so the host's own trap (or task) catches a panic
// from anywhere in the library without the library setting traps. When
// the hook returns, the panic ends the program as before. A null hook
// stops forwarding.
fn panicForward(extern c fn(*u8, i64) : void hook) unsafe {
    core.atomicStore(core.static<int>("rt.panicforward"), core.bitcast<int>(hook));
}

@nounwind
fn panicForwardCall(str msg) unsafe {
    let bits = core.atomicLoad(core.static<int>("rt.panicforward"));
    if bits == 0 { return; }
    let hook = core.bitcast<extern c fn(*u8, i64) : void>(bits);
    hook(core.strData(msg), i64(msg.len()));
}

// taskPanicExit is where every panic goes first: to the innermost
// panicTrap, else it ends the current task if it catches panics (after
// its panic hook if it has one), else to panicForward's hook; when none
// takes it, it returns (and the program aborts). It never returns into
// code that could unwind, so the panic functions stay ones that never
// return (@nounwind).
@nounwind
fn taskPanicExit(str msg) unsafe {
    trapJump(msg);
    // only a task catches a panic, and taskSpawn makes the first one: a
    // program that never spawns has the flag folded to zero, and with it
    // goes the scheduler this call would otherwise link in
    if core.static<int>("rt.tasks")[0] != 0 { taskPanicCatch(msg); }
    panicForwardCall(msg);
}

// taskPanicCatch ends the current task for a panic if it catches panics,
// after its panic hook if it has one; otherwise it returns.
@nounwind
fn taskPanicCatch(str msg) unsafe {
    let w = curWorker();
    if mem.isNull(w) || mem.isNull(w[0].cur) { return; }
    let t = w[0].cur[0].task;
    if mem.isNull(t) { return; }
    let arg = t[0].panicArg;
    if !mem.isNull(arg) {
        // once: a panic in the hook itself ends the task without it
        t[0].panicArg = mem.null<u8>();
        t[0].panicHook(arg, msg);
    }
    if t[0].recover == 0 { return; }
    // the hook may have parked and resumed on another worker
    let f = curWorker()[0].cur;
    t[0].panicMsg = msg;
    t[0].resultSize = -1; // no result to drop
    taskFinish(t);
    // the stack holds the abandoned frames: start this fiber afresh later
    let w2 = curWorker();
    w2[0].after = AFTER_PANIC;
    ctxSwitchOut(w2, f);
}

fn taskUnref(*TaskBlock t) unsafe {
    if core.atomicAdd(mem.addr(t[0].refs), -1) == 1 {
        if t[0].state == 1 && t[0].resultSize > 0 { t[0].dropResult(t[0].result); }
        mem.drop(mem.addr(t[0].panicMsg), 0);
        free(t[0].result);
        free(mem.cast<u8>(t));
    }
}

// taskJoin waits for the task h to finish (await, Task.wait). When the
// awaiting task is cancelled meanwhile, the awaited one is cancelled too
// (unless detached) and waited for, as dropping a future drops what it
// awaits, and then the awaiting task unwinds.
fn taskJoin(*u8 h) unsafe {
    if taskJoinUntil(h, true) { return; }
    let t = mem.cast<TaskBlock>(h);
    if core.atomicLoad(mem.addr(t[0].detached)) == 0 {
        taskCancel(t);
        taskJoinUntil(h, false);
    }
    taskUnwind();
}

// taskJoinUntil waits for h to finish; false when cancellable and the
// waiting task was cancelled first.
fn taskJoinUntil(*u8 h, bool cancellable) : bool unsafe {
    let t = mem.cast<TaskBlock>(h);
    loop {
        if core.atomicLoad(mem.addr(t[0].state)) == 1 { return true; }
        spinLock(mem.addr(t[0].lock));
        if t[0].state == 1 {
            spinUnlock(mem.addr(t[0].lock));
            return true;
        }
        var Parker p;
        var Waiter w;
        w.p = mem.addr(p);
        parkerInit(mem.addr(p));
        waitqPush(mem.addr(t[0].waiters), mem.addr(w));
        let r = parkerWait(mem.addr(p), mem.addr(t[0].lock), 0, cancellable);
        if core.atomicLoad(mem.addr(w.linked)) != 0 {
            spinLock(mem.addr(t[0].lock));
            waitqRemove(mem.addr(t[0].waiters), mem.addr(w));
            spinUnlock(mem.addr(t[0].lock));
        }
        parkerDone(mem.addr(p));
        if r == WAKE_CANCEL && cancellable && taskCancelled() {
            return core.atomicLoad(mem.addr(t[0].state)) == 1;
        }
    }
}

// taskWaitAny waits until one of the n tasks in hs has finished and
// returns its index; when the waiting task is cancelled first, it unwinds
// (-1).
fn taskWaitAny(*int hs, int n) : int unsafe {
    var ws = mem.cast<Waiter>(calloc(n > 0 ? n : 1, mem.size<Waiter>()));
    var Parker p;
    var found = -1;
    loop {
        var i = 0;
        while i < n {
            if core.atomicLoad(mem.addr(mem.cast<TaskBlock>(bitsPtr(hs[i]))[0].state)) == 1 {
                found = i;
                break;
            }
            i += 1;
        }
        if found >= 0 { break; }
        parkerInit(mem.addr(p));
        i = 0;
        while i < n && found < 0 {
            let t = mem.cast<TaskBlock>(bitsPtr(hs[i]));
            spinLock(mem.addr(t[0].lock));
            if t[0].state == 1 {
                found = i;
            } else {
                ws[i].p = mem.addr(p);
                waitqPush(mem.addr(t[0].waiters), mem.offset(ws, i));
            }
            spinUnlock(mem.addr(t[0].lock));
            i += 1;
        }
        var r = WAKE_OK;
        if found < 0 { r = parkerWait(mem.addr(p), mem.null<int>(), 0, true); }
        var j = 0;
        while j < n {
            if core.atomicLoad(mem.addr(ws[j].linked)) != 0 {
                let t = mem.cast<TaskBlock>(bitsPtr(hs[j]));
                spinLock(mem.addr(t[0].lock));
                waitqRemove(mem.addr(t[0].waiters), mem.offset(ws, j));
                spinUnlock(mem.addr(t[0].lock));
            }
            j += 1;
        }
        if found >= 0 {
            parkerAbandon(mem.addr(p));
            break;
        }
        parkerDone(mem.addr(p));
        if r == WAKE_CANCEL && taskCancelled() {
            taskUnwind();
            break;
        }
    }
    free(mem.cast<u8>(ws));
    found
}

fn taskResult(*u8 h) : *u8 unsafe {
    let t = mem.cast<TaskBlock>(h);
    if t[0].resultSize < 0 { panic("awaited task panicked: {t[0].panicMsg}"); }
    // a task that unwound has no result; one awaiting it that is cancelled
    // itself (unwinding) gets the zeroed one, which it never uses
    if t[0].unwound != 0 && !taskCancelled() { panic("awaited task was cancelled: it unwound without a result (Task.cancelled tells)"); }
    t[0].result
}

fn taskDone(*u8 h) : bool unsafe { core.atomicLoad(mem.addr(mem.cast<TaskBlock>(h)[0].state)) == 1 }

fn taskCancel(*TaskBlock t) unsafe {
    core.atomicStore(mem.addr(t[0].cancelled), 1);
    spinLock(mem.addr(t[0].lock));
    if t[0].state == 0 && !mem.isNull(t[0].fiber) { fiberInterrupt(t[0].fiber); }
    spinUnlock(mem.addr(t[0].lock));
}

// Task<T> is a running (or finished) background computation started with
// `spawn`. `await task` waits for it and yields its result. When the last
// Task value for an un-awaited task goes out of scope, the task is
// cancelled and waited for, so no task outlives its scope.
@zeroIsEmpty
struct Task<T> {
    priv *u8 h;
}

impl<T> Task<T> {
    fn done(view self) : bool { taskDone(self.h) }

    // wait waits for the task to finish, without taking its result (so a
    // panicked or cancelled task can be told apart before awaiting it). A
    // cancelled task waiting here cancels this one and unwinds, as await.
    fn wait(view self) { taskJoin(self.h); }

    // panicked is the message of the panic that ended the task (one that
    // called catchPanics), or null.
    fn panicked(view self) : str? unsafe {
        let t = mem.cast<TaskBlock>(self.h);
        if core.atomicLoad(mem.addr(t[0].state)) == 1 && t[0].resultSize < 0 { return t[0].panicMsg; }
        null
    }

    // cancelled reports whether the task ended by unwinding after it was
    // cancelled: it has no result then, and awaiting it panics.
    fn cancelled(view self) : bool unsafe {
        let t = mem.cast<TaskBlock>(self.h);
        core.atomicLoad(mem.addr(t[0].state)) == 1 && t[0].unwound != 0
    }

    // cancel asks the task to stop: it unwinds at its next wait (sleep,
    // await, channels, std.sync), running its defers and drops and
    // cancelling the task it awaits; socket waits return a Cancelled
    // error.
    fn cancel(view self) unsafe { taskCancel(mem.cast<TaskBlock>(self.h)); }

    // detach lets the task run to its end with nobody awaiting it: it is
    // not cancelled when its last handle goes away.
    fn detach(view self) unsafe { core.atomicStore(mem.addr(mem.cast<TaskBlock>(self.h)[0].detached), 1); }

    fn clone(view self) : Task<T> unsafe {
        let t = mem.cast<TaskBlock>(self.h);
        core.atomicAdd(mem.addr(t[0].handles), 1);
        core.atomicAdd(mem.addr(t[0].refs), 1);
        Task<T> { h: self.h }
    }

    fn drop(ref self) unsafe {
        let t = mem.cast<TaskBlock>(self.h);
        if core.atomicAdd(mem.addr(t[0].handles), -1) == 1 {
            if core.atomicLoad(mem.addr(t[0].state)) == 0 && core.atomicLoad(mem.addr(t[0].detached)) == 0 {
                taskCancel(t);
                taskJoinUntil(self.h, false);
            }
        }
        taskUnref(t);
    }
}

// all waits for two fallible tasks and returns both results, or the first error.
async fn all<A, B, E>(Task<A ! E> a, Task<B ! E> b) : (A, B) ! E {
    let ra = await a;
    let rb = await b;
    (ra?, rb?)
}

// join waits for two tasks and returns both results.
async fn join<A, B>(Task<A> a, Task<B> b) : (A, B) {
    let ra = await a;
    let rb = await b;
    (ra, rb)
}

// race waits until either task finishes and returns its index (0 or 1).
async fn race<A, B>(Task<A> a, Task<B> b) : int unsafe {
    var [2]int hs;
    hs[0] = ptrBits(a.h);
    hs[1] = ptrBits(b.h);
    taskWaitAny(mem.cast<int>(mem.addr(hs)), 2)
}

// select waits until one of the tasks finishes and returns its index
// (-1 for an empty list). The others keep running.
async fn select<T>(view List<Task<T>> tasks) : int unsafe {
    let n = tasks.len();
    if n == 0 { return -1; }
    let hs = mem.cast<int>(calloc(n, 8));
    var i = 0;
    while i < n {
        hs[i] = ptrBits(tasks[i].h);
        i += 1;
    }
    let r = taskWaitAny(hs, n);
    free(mem.cast<u8>(hs));
    r
}

// timeout is a task that finishes after d.
fn timeout(Duration d) : Task<bool> { spawn sleep(d) }

// yieldNow lets other tasks run before the current one continues.
fn yieldNow() unsafe { yield(); }

struct ThreadFn {
    fn() f;
}

// startThread runs f on a new OS thread of its own, outside the scheduler
// (for a loop that blocks for good, such as a signal or device reader).
fn startThread(fn() f) unsafe { startThreadStack(f, 0); }

// startThreadStack is startThread with a stack of at least stackBytes
// (0: the default, 8 MB on Linux, macOS and Windows), for deep recursion
// that a task's fixed stack can't hold.
fn startThreadStack(fn() f, int stackBytes) unsafe {
    assert(stackBytes >= 0, "startThreadStack: negative stack size");
    let b = mem.alloc<ThreadFn>(1);
    mem.write(b, 0, ThreadFn { f: f });
    threadSpawnFn(mem.cast<u8>(b), stackBytes);
}

fn threadFnMain(*u8 arg) : *u8 unsafe {
    let b = mem.cast<ThreadFn>(arg);
    b[0].f();
    mem.drop(b, 0);
    mem.free(b);
    mem.null<u8>()
}

// ---------------------------------------------------------------- Atomic

struct AtomicCell {
    int rc;
    int v;
}

// Atomic<T>: a value shared between threads: an integer, a bool, or any
// other plain value (no drop glue) of up to 8 bytes. Copies share the
// cell. The cell holds the value's bytes in its low sizeof(T) bytes and
// zeros above them, so compareSwap compares exactly the value's bytes.
@zeroIsEmpty
struct Atomic<T> {
    priv *AtomicCell p;
}

// atomicBits is v's bytes as a cell word: the low sizeof(T) bytes, zeros
// above (both targets are little-endian).
fn atomicBits<T>(T v) : int unsafe {
    var int w = 0;
    mem.cast<T>(mem.addr(w))[0] = v;
    w
}

// atomicValue is the T whose bytes are a cell word's low sizeof(T) bytes.
fn atomicValue<T>(int w) : T unsafe {
    var x = w;
    mem.cast<T>(mem.addr(x))[0]
}

// atomicAddAt adds v to the integer at p atomically, wrapping in T, and
// returns the value before (StorageImage2D.atomicAdd and
// MutSlice.atomicAdd on the CPU). The atomics work on 8-byte words: a
// narrower integer is changed by swapping in its word, aligned, with the
// sum in the integer's bytes and the others as they were.
fn atomicAddAt<T: Int>(*T p, T v) : T unsafe {
    if sizeof(T) == 8 { return atomicValue<T>(core.atomicAdd(mem.cast<int>(p), atomicBits(v))); }
    let a = core.bitcast<int>(p);
    let word = core.bitcast<*int>(a & -8);
    let shift = (a & 7) * 8;
    let mask = ((1 << (sizeof(T) * 8)) - 1) << shift;
    loop {
        let w = core.atomicLoad(word);
        let old = atomicValue<T>(w >> shift);
        let sum = (atomicBits(old + v) << shift) & mask;
        if core.atomicCas(word, w, (w & ~mask) | sum) { return old; }
    }
}

impl<T: Copy> Atomic<T> {
    fn new(T v) : Atomic<T> unsafe {
        comptime assert sizeof(T) <= 8, "Atomic<T> holds values of up to 8 bytes";
        let p = mem.alloc<AtomicCell>(1);
        mem.write(p, 0, AtomicCell { rc: 1, v: atomicBits(v) });
        Atomic<T> { p: p }
    }
    fn load(view self) : T unsafe { atomicValue<T>(core.atomicLoad(mem.addr(self.p[0].v))) }
    fn store(view self, T v) unsafe { core.atomicStore(mem.addr(self.p[0].v), atomicBits(v)); }
    fn swap(view self, T v) : T unsafe { atomicValue<T>(core.atomicXchg(mem.addr(self.p[0].v), atomicBits(v))) }
    fn compareSwap(view self, T expect, T v) : bool unsafe { core.atomicCas(mem.addr(self.p[0].v), atomicBits(expect), atomicBits(v)) }
    fn clone(view self) : Atomic<T> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Atomic<T> { p: self.p }
    }
    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.p[0].rc), -1) == 1 { mem.free(self.p); }
    }
    fn format(view self, ref StrBuf b, str spec) { core.fmt(ref b, self.load(), spec) }
}

impl<T: Int> Atomic<T> {
    // add adds d (wrapping in T) and returns the value before it.
    fn add(view self, T d) : T unsafe {
        let cell = mem.addr(self.p[0].v);
        if sizeof(T) == 8 { return atomicValue<T>(core.atomicAdd(cell, atomicBits(d))); }
        // narrower: a carry out of T's bytes would leave the cell no longer
        // the value's bytes, so swap in the wrapped sum instead
        loop {
            let w = core.atomicLoad(cell);
            let old = atomicValue<T>(w);
            if core.atomicCas(cell, w, atomicBits(old + d)) { return old; }
        }
    }
    // sub subtracts d (wrapping in T) and returns the value before it.
    fn sub(view self, T d) : T unsafe {
        let cell = mem.addr(self.p[0].v);
        if sizeof(T) == 8 { return atomicValue<T>(core.atomicAdd(cell, 0 - atomicBits(d))); }
        loop {
            let w = core.atomicLoad(cell);
            let old = atomicValue<T>(w);
            if core.atomicCas(cell, w, atomicBits(old - d)) { return old; }
        }
    }
}

// ---------------------------------------------------------------- Mutex

// TaskLock is a lock that parks a waiting task instead of its thread, so
// a task may wait (await, sleep, sockets) while holding it. locked is 0
// (free), 1 (held) or 2 (held, and tasks may be waiting): taking a free
// lock and releasing one nobody waits for are one atomic operation each,
// and a task that finds it held spins a little (critical sections are
// mostly short: a packet path's per-peer state) before it parks.
struct TaskLock {
    int lock;     // spin lock over waiters
    int locked;
    WaitQ waiters;
}

// TASK_LOCK_SPIN is how many times a task looks at a held lock before it
// parks.
const TASK_LOCK_SPIN = 128;

fn taskLockAcquire(*TaskLock l) unsafe {
    let st = mem.addr(l[0].locked);
    if core.atomicCas(st, 0, 1) { return; }
    var n = 0;
    while n < TASK_LOCK_SPIN {
        if core.atomicLoad(st) == 0 && core.atomicCas(st, 0, 1) { return; }
        n += 1;
    }
    loop {
        spinLock(mem.addr(l[0].lock));
        // 2: whoever releases it next wakes a waiter
        if core.atomicXchg(st, 2) == 0 {
            spinUnlock(mem.addr(l[0].lock));
            return;
        }
        var Parker p;
        var Waiter w;
        w.p = mem.addr(p);
        parkerInit(mem.addr(p));
        waitqPush(mem.addr(l[0].waiters), mem.addr(w));
        parkerWait(mem.addr(p), mem.addr(l[0].lock), 0, false);
        if core.atomicLoad(mem.addr(w.linked)) != 0 {
            spinLock(mem.addr(l[0].lock));
            waitqRemove(mem.addr(l[0].waiters), mem.addr(w));
            spinUnlock(mem.addr(l[0].lock));
        }
        parkerDone(mem.addr(p));
    }
}

fn taskLockTry(*TaskLock l) : bool unsafe { core.atomicCas(mem.addr(l[0].locked), 0, 1) }

fn taskLockRelease(*TaskLock l) unsafe {
    if core.atomicXchg(mem.addr(l[0].locked), 0) != 2 { return; }
    spinLock(mem.addr(l[0].lock));
    waitqWakeOne(mem.addr(l[0].waiters), WAKE_OK);
    spinUnlock(mem.addr(l[0].lock));
}

struct MutexBox<T> {
    int rc;
    TaskLock tl;
    T value;
}

// Mutex<T>: a value guarded by a lock. Copies share the value. A task
// waiting for the lock is parked, not its thread, and the lock may be
// held across an await.
@zeroIsEmpty
struct Mutex<T> {
    priv *MutexBox<T> p;
}

impl<T> Mutex<T> {
    fn new(T v) : Mutex<T> unsafe {
        let p = mem.alloc<MutexBox<T>>(1);
        mem.write(p, 0, MutexBox<T> {
            rc: 1,
            tl: TaskLock { lock: 0, locked: 0, waiters: WaitQ { head: mem.null<Waiter>(), tail: mem.null<Waiter>() } },
            value: mem.take(v),
        });
        Mutex<T> { p: p }
    }

    // lock runs f with exclusive access to the value.
    fn lock(view self, fn(ref T) f) unsafe {
        taskLockAcquire(mem.addr(self.p[0].tl));
        f(ref self.p[0].value);
        taskLockRelease(mem.addr(self.p[0].tl));
    }

    // tryLock runs f with exclusive access if the lock is free now, and
    // reports whether it did.
    fn tryLock(view self, fn(ref T) f) : bool unsafe {
        if !taskLockTry(mem.addr(self.p[0].tl)) { return false; }
        f(ref self.p[0].value);
        taskLockRelease(mem.addr(self.p[0].tl));
        true
    }

    fn get(view self) : T unsafe {
        taskLockAcquire(mem.addr(self.p[0].tl));
        let v = self.p[0].value;
        taskLockRelease(mem.addr(self.p[0].tl));
        v
    }

    fn set(view self, T v) unsafe {
        taskLockAcquire(mem.addr(self.p[0].tl));
        mem.drop(mem.addr(self.p[0].value), 0);
        mem.write(mem.addr(self.p[0].value), 0, mem.take(v));
        taskLockRelease(mem.addr(self.p[0].tl));
    }

    fn clone(view self) : Mutex<T> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Mutex<T> { p: self.p }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.p[0].rc), -1) == 1 {
            mem.drop(mem.addr(self.p[0].value), 0);
            mem.free(self.p);
        }
    }
}

// TaskSync is Sync's lock and condition for code that runs in tasks:
// waiting for the lock or the condition parks the task (a thread outside
// a task blocks), and the lock may be held across a wait. Copies share it.
struct TaskSyncBox {
    TaskLock tl;
    WaitQ cv;
}

struct TaskSync {
    *TaskSyncBox p;
}

fn taskSyncNew() : TaskSync unsafe {
    let p = mem.alloc<TaskSyncBox>(1);
    mem.write(p, 0, TaskSyncBox {
        tl: TaskLock { lock: 0, locked: 0, waiters: WaitQ { head: mem.null<Waiter>(), tail: mem.null<Waiter>() } },
        cv: WaitQ { head: mem.null<Waiter>(), tail: mem.null<Waiter>() },
    });
    TaskSync { p: p }
}

fn taskSyncLock(view TaskSync s) unsafe { taskLockAcquire(mem.addr(s.p[0].tl)); }
fn taskSyncUnlock(view TaskSync s) unsafe { taskLockRelease(mem.addr(s.p[0].tl)); }

// taskSyncWaitFor releases the lock, waits for a notify, at most ns
// nanoseconds (0: no limit), then takes the lock again.
fn taskSyncWaitFor(view TaskSync s, int ns) unsafe {
    let tl = mem.addr(s.p[0].tl);
    let spin = mem.addr(tl[0].lock);
    spinLock(spin);
    if core.atomicXchg(mem.addr(tl[0].locked), 0) == 2 { waitqWakeOne(mem.addr(tl[0].waiters), WAKE_OK); }
    var Parker p;
    var Waiter w;
    w.p = mem.addr(p);
    parkerInit(mem.addr(p));
    waitqPush(mem.addr(s.p[0].cv), mem.addr(w));
    parkerWait(mem.addr(p), spin, ns > 0 ? nowNanos() + ns : 0, false);
    if core.atomicLoad(mem.addr(w.linked)) != 0 {
        spinLock(spin);
        waitqRemove(mem.addr(s.p[0].cv), mem.addr(w));
        spinUnlock(spin);
    }
    parkerDone(mem.addr(p));
    taskLockAcquire(tl);
}

fn taskSyncWait(view TaskSync s) unsafe { taskSyncWaitFor(s, 0); }

// taskSyncNotify wakes every waiter (call it holding the lock or not).
fn taskSyncNotify(view TaskSync s) unsafe {
    let spin = mem.addr(s.p[0].tl.lock);
    spinLock(spin);
    waitqWakeAll(mem.addr(s.p[0].cv), WAKE_OK);
    spinUnlock(spin);
}

fn taskSyncFree(view TaskSync s) unsafe { mem.free(s.p); }

// ---------------------------------------------------------------- Chan

struct ChanBox<T> {
    int rc;
    int lock;        // spin lock: everything below
    *T buf;
    int cap;         // ring size
    int limit;       // most values held (0: unbounded, the ring grows)
    int head;
    int count;
    bool closed;
    int senders;     // Sender handles (mpsc); closing when the last goes
    WaitQ recvq;
    WaitQ sendq;
    // A rendezvous channel (Chan.unbuffered) holds one value in flight. A
    // blocking send waits until a receiver takes its value: puts and takes
    // count the values, and a send's value is taken once takes reaches its
    // ticket (puts after its put).
    bool rendezvous;
    int puts;
    int takes;
    WaitQ takenq;    // blocking senders waiting for their value to be taken
}

fn chanNew<T>(int limit) : *ChanBox<T> unsafe {
    if limit < 0 {
        let p = chanNew<T>(1);
        p[0].rendezvous = true;
        return p;
    }
    let cap = limit > 0 ? limit : 16;
    let p = mem.alloc<ChanBox<T>>(1);
    mem.write(p, 0, ChanBox<T> {
        rc: 1, lock: 0, buf: mem.alloc<T>(cap), cap: cap, limit: limit, head: 0, count: 0,
        closed: false, senders: 0,
        recvq: WaitQ { head: mem.null<Waiter>(), tail: mem.null<Waiter>() },
        sendq: WaitQ { head: mem.null<Waiter>(), tail: mem.null<Waiter>() },
        rendezvous: false, puts: 0, takes: 0,
        takenq: WaitQ { head: mem.null<Waiter>(), tail: mem.null<Waiter>() },
    });
    p
}

// chanGrow doubles an unbounded channel's ring (lock held).
fn chanGrow<T>(*ChanBox<T> c) unsafe {
    let nc = c[0].cap * 2;
    let nb = mem.alloc<T>(nc);
    var i = 0;
    while i < c[0].count {
        mem.write(nb, i, mem.read(c[0].buf, (c[0].head + i) % c[0].cap));
        i += 1;
    }
    mem.free(c[0].buf);
    c[0].buf = nb;
    c[0].cap = nc;
    c[0].head = 0;
}

// chanWait parks the caller on q (lock held; released, and not held on
// return) until woken, deadline or cancellation; returns the WAKE_ reason.
fn chanWait(*int lock, *WaitQ q, int deadline) : int unsafe {
    var Parker p;
    var Waiter w;
    w.p = mem.addr(p);
    parkerInit(mem.addr(p));
    waitqPush(q, mem.addr(w));
    let r = parkerWait(mem.addr(p), lock, deadline, true);
    if core.atomicLoad(mem.addr(w.linked)) != 0 {
        spinLock(lock);
        waitqRemove(q, mem.addr(w));
        spinUnlock(lock);
    }
    parkerDone(mem.addr(p));
    r
}

// chanSend puts v in c, waiting for room until deadline (0: no limit);
// 0 sent, 1 closed, 2 timed out or cancelled (v is dropped then; a
// cancelled task unwinds).
fn chanSend<T>(*ChanBox<T> c, T v, int deadline, bool wait) : int unsafe {
    let lock = mem.addr(c[0].lock);
    spinLock(lock);
    loop {
        if c[0].closed {
            spinUnlock(lock);
            return 1;
        }
        if c[0].limit == 0 && c[0].count == c[0].cap { chanGrow(c); }
        if c[0].count < c[0].cap && (c[0].limit == 0 || c[0].count < c[0].limit) {
            mem.write(c[0].buf, (c[0].head + c[0].count) % c[0].cap, mem.take(v));
            c[0].count += 1;
            waitqWakeOne(mem.addr(c[0].recvq), WAKE_OK);
            if c[0].rendezvous {
                c[0].puts += 1;
                if wait { return chanAwaitTake(c, c[0].puts, deadline); }
            }
            spinUnlock(lock);
            return 0;
        }
        if !wait || taskCancelled() {
            spinUnlock(lock);
            if wait { taskUnwind(); }
            return 2;
        }
        let r = chanWait(lock, mem.addr(c[0].sendq), deadline);
        if r == WAKE_CANCEL { taskUnwind(); }
        if r == WAKE_TIMEOUT || r == WAKE_CANCEL { return 2; }
        spinLock(lock);
    }
}

// chanAwaitTake waits (lock held; not held on return) until a receiver
// takes the value of a rendezvous send with this ticket. When the channel
// is closed, or the wait times out or is cancelled, before that, the send
// takes its value back (it is the one in flight) and fails as chanSend
// does.
fn chanAwaitTake<T>(*ChanBox<T> c, int ticket, int deadline) : int unsafe {
    let lock = mem.addr(c[0].lock);
    var r = WAKE_OK;
    loop {
        if c[0].takes >= ticket {
            spinUnlock(lock);
            return 0;
        }
        if c[0].closed || r == WAKE_TIMEOUT || r == WAKE_CANCEL || taskCancelled() { break; }
        r = chanWait(lock, mem.addr(c[0].takenq), deadline);
        spinLock(lock);
    }
    mem.drop(c[0].buf, c[0].head);
    c[0].count = 0;
    c[0].puts -= 1;
    waitqWakeOne(mem.addr(c[0].sendq), WAKE_OK);
    let closed = c[0].closed;
    spinUnlock(lock);
    if !closed && r != WAKE_TIMEOUT { taskUnwind(); }
    closed ? 1 : 2
}

// chanRecv takes the next value, waiting until deadline (0: no limit);
// null when closed and empty, timed out or cancelled (a cancelled task
// unwinds).
fn chanRecv<T>(*ChanBox<T> c, int deadline, bool wait) : T? unsafe {
    let lock = mem.addr(c[0].lock);
    spinLock(lock);
    loop {
        if c[0].count > 0 {
            let v = mem.read(c[0].buf, c[0].head);
            c[0].head = (c[0].head + 1) % c[0].cap;
            c[0].count -= 1;
            waitqWakeOne(mem.addr(c[0].sendq), WAKE_OK);
            if c[0].rendezvous {
                c[0].takes += 1;
                waitqWakeAll(mem.addr(c[0].takenq), WAKE_OK);
            }
            // another receiver may take the next value
            if c[0].count > 0 { waitqWakeOne(mem.addr(c[0].recvq), WAKE_OK); }
            spinUnlock(lock);
            return v;
        }
        if c[0].closed || !wait || taskCancelled() {
            let cancelled = wait && !c[0].closed;
            spinUnlock(lock);
            if cancelled { taskUnwind(); }
            return null;
        }
        let r = chanWait(lock, mem.addr(c[0].recvq), deadline);
        if r == WAKE_CANCEL { taskUnwind(); }
        if r == WAKE_TIMEOUT || r == WAKE_CANCEL { return null; }
        spinLock(lock);
    }
}

fn chanClose<T>(*ChanBox<T> c) unsafe {
    spinLock(mem.addr(c[0].lock));
    c[0].closed = true;
    waitqWakeAll(mem.addr(c[0].recvq), WAKE_OK);
    waitqWakeAll(mem.addr(c[0].sendq), WAKE_OK);
    waitqWakeAll(mem.addr(c[0].takenq), WAKE_OK);
    spinUnlock(mem.addr(c[0].lock));
}

fn chanRelease<T>(*ChanBox<T> c) unsafe {
    if core.atomicAdd(mem.addr(c[0].rc), -1) == 1 {
        while c[0].count > 0 {
            mem.drop(c[0].buf, c[0].head);
            c[0].head = (c[0].head + 1) % c[0].cap;
            c[0].count -= 1;
        }
        mem.free(c[0].buf);
        mem.free(c);
    }
}

// Chan<T>: a multi-producer multi-consumer queue, bounded by default.
// Copies share it. A full send or an empty receive parks the task (or
// blocks the thread outside a task). `for x in ch` receives until the
// channel is closed and empty.
@zeroIsEmpty
struct Chan<T> {
    priv *ChanBox<T> p;
}

impl<T> Chan<T> {
    // new makes a channel holding at most capacity values.
    fn new(int capacity = 64) : Chan<T> unsafe { Chan<T> { p: chanNew<T>(capacity < 1 ? 1 : capacity) } }

    // unbounded makes a channel whose sends never wait.
    fn unbounded() : Chan<T> unsafe { Chan<T> { p: chanNew<T>(0) } }

    // unbuffered makes a rendezvous channel, as Go's make(chan T): send
    // waits until a receiver has taken the value (sendTimeout gives up,
    // and takes it back, after d). trySend does not wait for a receiver:
    // it puts the value in the one slot if the slot is free.
    fn unbuffered() : Chan<T> unsafe { Chan<T> { p: chanNew<T>(-1) } }

    // send waits while the channel is full; false if it is closed. A
    // cancelled task that would wait unwinds instead.
    fn send(view self, T v) : bool unsafe { chanSend(self.p, mem.take(v), 0, true) == 0 }

    // sendTimeout is send giving up after d; false then.
    fn sendTimeout(view self, T v, Duration d) : bool unsafe { chanSend(self.p, mem.take(v), nowNanos() + d.nanos, true) == 0 }

    // trySend sends only if there is room now.
    fn trySend(view self, T v) : bool unsafe { chanSend(self.p, mem.take(v), 0, false) == 0 }

    // recv waits until a value arrives; null once closed and drained. A
    // cancelled task that would wait unwinds instead.
    fn recv(view self) : T? unsafe { chanRecv(self.p, 0, true) }

    // recvTimeout is recv giving up after d.
    fn recvTimeout(view self, Duration d) : T? unsafe { chanRecv(self.p, nowNanos() + d.nanos, true) }

    fn tryRecv(view self) : T? unsafe { chanRecv(self.p, 0, false) }

    fn close(view self) unsafe { chanClose(self.p); }

    fn isClosed(view self) : bool unsafe {
        spinLock(mem.addr(self.p[0].lock));
        let c = self.p[0].closed;
        spinUnlock(mem.addr(self.p[0].lock));
        c
    }

    // len is the values waiting (0 always for an unbuffered channel).
    fn len(view self) : int unsafe { self.p[0].rendezvous ? 0 : self.p[0].count }

    fn next(ref self) : T? { self.recv() }

    // sender is a sending handle; the channel closes when every sender
    // made this way is gone (mpsc), so receivers see the end.
    fn sender(view self) : Sender<T> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        core.atomicAdd(mem.addr(self.p[0].senders), 1);
        Sender<T> { p: self.p }
    }

    fn clone(view self) : Chan<T> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Chan<T> { p: self.p }
    }

    fn drop(ref self) unsafe { chanRelease(self.p); }
}

// Sender<T> sends on a Chan<T>; when the last Sender of a channel is
// dropped, the channel is closed.
@zeroIsEmpty
struct Sender<T> {
    priv *ChanBox<T> p;
}

impl<T> Sender<T> {
    fn send(view self, T v) : bool unsafe { chanSend(self.p, mem.take(v), 0, true) == 0 }
    fn sendTimeout(view self, T v, Duration d) : bool unsafe { chanSend(self.p, mem.take(v), nowNanos() + d.nanos, true) == 0 }
    fn trySend(view self, T v) : bool unsafe { chanSend(self.p, mem.take(v), 0, false) == 0 }
    fn isClosed(view self) : bool unsafe {
        spinLock(mem.addr(self.p[0].lock));
        let c = self.p[0].closed;
        spinUnlock(mem.addr(self.p[0].lock));
        c
    }

    fn clone(view self) : Sender<T> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        core.atomicAdd(mem.addr(self.p[0].senders), 1);
        Sender<T> { p: self.p }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.p[0].senders), -1) == 1 { chanClose(self.p); }
        chanRelease(self.p);
    }
}

// ---------------------------------------------------------------- Arena

// ArenaState is the arena's bookkeeping, allocated apart from its memory
// and never freed (a few words per arena), so slices can check gen even
// after free(). gen counts reset() and free() calls.
struct ArenaState {
    *u8 base;
    int cap;
    int used;
    int gen;
}

// Arena: bump allocation for per-frame / per-level data. Everything
// allocated from it is released at once by reset() or free(). Values that
// need drop glue (strings, lists) cannot live in an arena.
struct Arena {
    priv *ArenaState s;
}

impl Arena {
    fn new(int bytes) : Arena unsafe {
        let s = mem.alloc<ArenaState>(1);
        let cap = bytes < 16 ? 16 : bytes;
        let base = calloc(1, cap + 16);
        if mem.isNull(base) { panic("arena: out of memory ({cap} bytes)"); }
        mem.write(s, 0, ArenaState { base: base, cap: cap, used: 0, gen: 0 });
        Arena { s: s }
    }

    // alloc returns n zeroed elements. The ArenaSlice is checked on every
    // access: after reset() or free() it panics instead of reading memory
    // that was handed out again or given back.
    fn alloc<T>(view self, int n) : ArenaSlice<T> unsafe {
        if mem.needsDrop<T>() { panic("arena: {core.typeName<T>()} needs drop glue and cannot live in an arena"); }
        if n < 0 { panic("arena: negative count {n}"); }
        let st = self.s;
        if mem.isNull(st[0].base) { panic("arena: alloc after free()"); }
        let al = mem.align<T>();
        var off = (st[0].used + al - 1) / al * al;
        let es = mem.size<T>();
        if off > st[0].cap || (es > 0 && n > (st[0].cap - off) / es) {
            panic("arena: out of memory (need {n} * {es} bytes at {off}, have {st[0].cap})");
        }
        let size = es * n;
        let p = mem.offset(st[0].base, off);
        if size > 0 { memset(p, 0, size); }
        st[0].used = off + size;
        ArenaSlice<T> { ptr: mem.cast<T>(p), count: n, st: st, gen: st[0].gen }
    }

    fn used(view self) : int unsafe { self.s[0].used }
    fn capacity(view self) : int unsafe { self.s[0].cap }

    // reset makes all memory available again in O(1). Slices allocated
    // before it panic when used.
    fn reset(view self) unsafe {
        self.s[0].used = 0;
        self.s[0].gen += 1;
    }

    fn free(view self) unsafe {
        if !mem.isNull(self.s[0].base) {
            free(self.s[0].base);
            self.s[0].base = mem.null<u8>();
            self.s[0].used = 0;
            self.s[0].gen += 1;
        }
    }
}

// ArenaSlice<T>: the elements an Arena allocated. Indexing, len and for
// loops work as on a Slice<T>, and Slice's other methods (filter, map,
// ...) are reached through asSlice; asMutSlice gives a MutSlice<T>
// (sortInPlace, ...). Every access first checks that the arena has not
// been reset or freed since the allocation (the check is left out with
// --unchecked). A slice taken with asSlice() or asMutSlice() is a plain
// view and is not checked again.
struct ArenaSlice<T> {
    priv *T ptr;
    priv int count;
    priv *ArenaState st;
    priv int gen;
}

impl<T> ArenaSlice<T> {
    fn len(view self) : int { self.count }
    fn isEmpty(view self) : bool { self.count == 0 }

    // live reports whether the arena still holds these elements.
    fn live(view self) : bool unsafe { self.st[0].gen == self.gen }

    fn slot(view self, int i) : *T unsafe {
        if core.checks() && self.st[0].gen != self.gen { arenaStale(); }
        mem.offset(self.ptr, core.checkIndex(i, self.count))
    }

    fn asSlice(view self) : Slice<T> unsafe {
        if core.checks() && self.st[0].gen != self.gen { arenaStale(); }
        Slice<T>.fromRaw(self.ptr, self.count)
    }

    // asMutSlice is asSlice with write access to the elements; bic
    // refuses it where the ArenaSlice itself may not be changed.
    fn asMutSlice(view self) : MutSlice<T> unsafe {
        if core.checks() && self.st[0].gen != self.gen { arenaStale(); }
        MutSlice<T>.fromRaw(self.ptr, self.count)
    }

    fn format(view self, ref StrBuf b, str spec) { self.asSlice().formatInto(ref b, spec) }
}

fn arenaStale() : never { panic("arena slice used after reset/free") }
