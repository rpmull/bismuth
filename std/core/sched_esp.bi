// Scheduler pieces for the ESP32 chips: one worker, on the program's own
// thread, which runs the tasks whenever that waits (espRound), and tasks
// on stacks from the heap. The switch between stacks is the backend's
// (compiler/mesp/rt.bi).

@cname("__bi_ctx_switch") extern c fn espSwitch(*u32 save, u32 to);
@cname("__bi_ctx_entry") extern c fn espEntry();
@cname("__bi_setjmp") extern c fn trapCapture(*u8 jb) : i32;
@cname("__bi_longjmp") extern c fn trapResumeC(*u8 jb, i32 v);

fn trapResume(*u8 ctx) unsafe { trapResumeC(ctx, 1); }

const RT_TRAPBUF = 128;
const RT_CANARY_BYTES = 32;
const RT_STACK_WARM = 1024;
// a task's stack, unless std.esp's setTaskStack gives another size
const RT_ESP_STACK = 6144;

fn ctxWorkerInit(*Worker w) {}
fn ctxThreadInit(*Worker w) {}
fn ctxThreadExit(*Worker w) {}
fn ctxFiberInit(*Fiber f) {}

fn ctxFiberCool(*Fiber f) unsafe {
    if f[0].started != 0 {
        core.atomicAdd(mem.addr(sched()[0].nwarm), -1);
        stackCooled(f);
        free(f[0].stack);
        f[0].stack = mem.null<u8>();
    }
    f[0].started = 0;
    f[0].sp = mem.null<u8>();
}

fn ctxFiberTrim(*Fiber f) {}

fn espStackSize() : int unsafe {
    let n = espCells()[3];
    n > 0 ? n : RT_ESP_STACK
}

fn ctxStacksReserved() : int unsafe { core.atomicLoad(mem.addr(sched()[0].nwarm)) * espStackSize() }

// where the worker's own stack was left, and the fiber's
fn espWorkerSp() : *u32 unsafe { mem.cast<u32>(core.static<int>("rt.espsp")) }

fn ctxSwitchIn(*Worker w, *Fiber f) unsafe {
    if f[0].started == 0 {
        let size = espStackSize();
        f[0].stack = malloc(size);
        if mem.isNull(f[0].stack) { espFatal("scheduler: out of memory for a task's stack"); }
        memset(f[0].stack, 0, RT_CANARY_BYTES);
        f[0].started = 1;
        core.atomicAdd(mem.addr(sched()[0].nwarm), 1);
        stackWarmed(f, size);
        f[0].sp = espFirst(mem.offset(f[0].stack, size), core.fnAddr(fiberMain));
    }
    espSwitch(espWorkerSp(), u32.wrap(core.bitcast<int>(f[0].sp)));
}

fn ctxSwitchOut(*Worker w, *Fiber f) unsafe {
    let sp = mem.cast<u32>(mem.addr(f[0].sp));
    sp[1] = 0;
    espSwitch(sp, espWorkerSp()[0]);
}

// ctxCheck ends the program if f's stack overflowed: its bottom bytes stay
// zero until a frame reaches them.
fn ctxCheck(*Fiber f) unsafe {
    if mem.isNull(f[0].stack) { return; }
    let w = mem.cast<int>(f[0].stack);
    if w[0] | w[1] | w[2] | w[3] != 0 { espFatal("task stack overflow: a task's stack is {espStackSize()} bytes (std.esp's setTaskStack)"); }
}

// pollWait waits up to timeoutNs (-1: until something wakes it: an
// interrupt's handler that calls pollWake).
fn pollWait(int timeoutNs) unsafe {
    let c = espCells();
    let from = nowNanos();
    while core.atomicLoad(mem.addr(c[0])) == 0 {
        var left = -1;
        if timeoutNs >= 0 {
            left = timeoutNs - (nowNanos() - from);
            if left <= 0 { break; }
        }
        espWaitSome(left);
    }
    core.atomicStore(mem.addr(c[0]), 0);
}

fn pollWake() unsafe { core.atomicStore(mem.addr(espCells()[0]), 1); }

// espRound runs every task that can run now, then, if none could, waits up
// to waitNs (-1: until woken) for a timer or an interrupt.
fn espRound(int waitNs) unsafe {
    let s = sched();
    let w = core.atomicLoad(mem.addr(s[0].started)) == 2 ? workerAt(0) : mem.null<Worker>();
    if mem.isNull(w) || !mem.isNull(w[0].cur) {
        if waitNs != 0 { pollWait(waitNs); }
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
    pollWait(timeout);
    runTimers();
}
