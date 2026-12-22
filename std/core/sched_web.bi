// Scheduler pieces for the web (wasm32): one thread, and fibers on
// JavaScript Promise Integration (JSPI).
//
// The page has one thread, so the scheduler has one worker and no
// monitor: the program's own thread runs the tasks whenever it waits
// (syncWait, sleepRaw and the idle wait in sys_web.bi run a round of
// them), as a single-threaded event loop does. Each fiber is a call of
// fiberMain that JSPI made suspendable (WebAssembly.promising): switching
// to a fiber resumes its call, switching out suspends it, both through
// the runtime's __bi_fiber_* imports (runtime.js), which the program's
// own call of main, itself suspendable, waits in. A fiber's data stack
// (the shadow stack, in linear memory) is RT_WEB_STACK bytes of its own;
// the stack pointer is saved around each switch, as registers are.
//
// Without JSPI (Node before 24, browsers before it shipped) spawn fails
// with a message saying so. Sockets have no poller here: the web has no
// sockets, so pollRegister refuses every descriptor.

extern c fn __bi_fiber_switch_in(*u8 f, *u8 entry, *u8 stackTop, i32 started);
extern c fn __bi_fiber_switch_out(*u8 f);
extern c fn __bi_fiber_drop(*u8 f);
extern c fn __bi_sp_get() : *u8;
extern c fn __bi_sp_set(*u8 sp);
extern c fn __bi_idle(int timeoutNs);
extern c fn __bi_idle_wake();

const RT_WEB_STACK = 262144;   // a fiber's data stack
const RT_CANARY_BYTES = 256;
const RT_TRAPBUF = 528;

// panicTrap's capture and resume: the web has no setjmp, so a trapped
// panic ends the program as an untrapped one does.
@cname("_setjmp") extern c fn trapCapture(*u8 jb) : i32;
@cname("_longjmp") extern c fn trapResumeC(*u8 jb, i32 v);

fn trapResume(*u8 ctx) unsafe { trapResumeC(ctx, 1); }

struct PollOs {
    int unused;
}

// RT_STACK_WARM is what a started fiber's stack counts in
// rtStackBytesCommitted.
const RT_STACK_WARM = 16384;

fn ctxWorkerInit(*Worker w) {}
fn ctxThreadInit(*Worker w) {}
fn ctxThreadExit(*Worker w) {}
fn ctxFiberInit(*Fiber f) {}

// ctxFiberCool forgets an idle fiber's suspended call; it starts afresh
// when next used (its data stack is kept).
fn ctxFiberCool(*Fiber f) unsafe {
    if f[0].started != 0 {
        core.atomicAdd(mem.addr(sched()[0].nwarm), -1);
        stackCooled(f);
        __bi_fiber_drop(mem.cast<u8>(f));
    }
    f[0].started = 0;
    f[0].sp = mem.null<u8>();
}

fn ctxFiberTrim(*Fiber f) {}

fn ctxStacksReserved() : int unsafe { core.atomicLoad(core.static<int>("rt.webStacks")) }

fn ctxSwitchIn(*Worker w, *Fiber f) unsafe {
    let sp = __bi_sp_get();
    if f[0].started != 0 {
        __bi_fiber_switch_in(mem.cast<u8>(f), mem.null<u8>(), mem.null<u8>(), 1);
        __bi_sp_set(sp);
        return;
    }
    if mem.isNull(f[0].stack) {
        f[0].stack = calloc(1, RT_WEB_STACK);
        if mem.isNull(f[0].stack) { webFatal("scheduler: out of memory for a task's stack"); }
        core.atomicAdd(core.static<int>("rt.webStacks"), RT_WEB_STACK);
    }
    f[0].started = 1;
    core.atomicAdd(mem.addr(sched()[0].nwarm), 1);
    stackWarmed(f, RT_STACK_WARM);
    __bi_fiber_switch_in(mem.cast<u8>(f), core.fnAddr(fiberMain), mem.offset(f[0].stack, RT_WEB_STACK), 0);
    __bi_sp_set(sp);
}

// ctxCheck ends the program if f's data stack overflowed: its bottom bytes stay
// zero until a frame reaches them.
fn ctxCheck(*Fiber f) unsafe {
    if mem.isNull(f[0].stack) { return; }
    let w = mem.cast<int>(f[0].stack);
    var any = 0;
    var i = 0;
    while i < RT_CANARY_BYTES / 8 {
        any = any | w[i];
        i += 1;
    }
    if any != 0 { webFatal("task stack overflow (a task's stack is {RT_WEB_STACK / 1024} KiB on the web)"); }
}

fn ctxSwitchOut(*Worker w, *Fiber f) unsafe {
    let sp = __bi_sp_get();
    f[0].sp = sp;
    __bi_fiber_switch_out(mem.cast<u8>(f));
    __bi_sp_set(sp);
}

fn pollNow(int fd, bool write) : bool { true }
fn pollArm(*PollDesc pd, bool write) {}
fn pollInit() {}
fn pollRegister(*PollDesc pd) : bool { false }
fn pollDeregister(*PollDesc pd) {}

// pollWait waits up to timeoutNs (-1: until woken) for the page: its
// timers, input and animation frames, which wake it through
// __bi_idle_wake.
fn pollWait(int timeoutNs) unsafe { __bi_idle(timeoutNs); }

fn pollWake() unsafe { __bi_idle_wake(); }

// webTurn gives every task that can run now one turn. A call that waits for
// the page by itself, not through webRound, calls it (std.gfx's commit,
// which waits for the next frame): a program that never waits otherwise,
// as a game's loop does not, would leave its tasks standing.
fn webTurn() unsafe {
    let s = sched();
    if core.atomicLoad(mem.addr(s[0].started)) != 2 { return; }
    let w = workerAt(0);
    if !mem.isNull(w[0].cur) {
        yield();
        return;
    }
    runTimers();
    // (those there now: one that yields again waits for the next turn)
    var n = rqLen(w) + core.atomicLoad(mem.addr(s[0].gLen)) + (core.atomicLoad(mem.addr(w[0].runnext)) != 0 ? 1 : 0);
    while n > 0 {
        var f = rqGet(w);
        if mem.isNull(f) { f = gGet(w); }
        if mem.isNull(f) { return; }
        runFiber(w, f);
        n -= 1;
    }
}

// webRound runs every task that can run now, then, if none could, waits
// up to waitNs (-1: until woken) for a timer or the page. It is how the
// program's one thread runs tasks: sys_web.bi's waits call it. A task
// calling it (only syncWait's waits, which tasks don't use) just waits.
fn webRound(int waitNs) unsafe {
    let s = sched();
    if core.atomicLoad(mem.addr(s[0].started)) != 2 {
        if waitNs != 0 { __bi_idle(waitNs); }
        return;
    }
    let w = workerAt(0);
    if !mem.isNull(w[0].cur) {
        if waitNs != 0 { __bi_idle(waitNs); }
        return;
    }
    var ran = false;
    loop {
        runTimers();
        var f = rqGet(w);
        if mem.isNull(f) { f = gGet(w); }
        if mem.isNull(f) { break; }
        runFiber(w, f);
        ran = true;
    }
    if ran || waitNs == 0 { return; }
    var timeout = waitNs;
    let next = core.atomicLoad(mem.addr(s[0].tNext));
    if next != 0 {
        var left = next - nowNanos();
        if left < 0 { left = 0; }
        if timeout < 0 || left < timeout { timeout = left; }
    }
    __bi_idle(timeout);
    runTimers();
}
