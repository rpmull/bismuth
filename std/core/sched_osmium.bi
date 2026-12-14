// Scheduler pieces for Osmium OS: M:N fibers on OSMX OS threads (both x86-64
// and AArch64), using the PE/EFI runtime helpers __bi_setjmp, __bi_longjmp,
// and __bi_cpu_call_on_stack, with demand-paged fiber stacks via PROC_MMAP
// and futex-backed poller wakeups.

@cname("__bi_setjmp") extern c fn trapCapture(*u8 jb) : i32;
@cname("__bi_longjmp") extern c fn trapResumeC(*u8 jb, i32 v);
@cname("__bi_cpu_call_on_stack") unsafe extern c fn osmCallOnStack(*u8 f, *u8 arg, *u8 sp);

const RT_JMPBUF = 256;
const RT_TRAPBUF = 256;
const RT_GUARD = 4096;
const RT_CANARY_BYTES = 256;
const RT_STACK_WARM = 16384;

fn trapResume(*u8 ctx) unsafe { trapResumeC(ctx, i32(1)); }

struct PollOs {
    int unused;
}

struct OsmStackSlabs {
    int lock;
    int mapped;
}

fn osmStackSlabs() : *OsmStackSlabs unsafe { core.static<OsmStackSlabs>("rt.osmstacks") }

fn ctxWorkerInit(*Worker w) unsafe {
    w[0].ctx = efiCalloc(1, RT_JMPBUF);
    w[0].uc = mem.null<u8>();
}

fn ctxThreadInit(*Worker w) {}
fn ctxThreadExit(*Worker w) {}

fn ctxFiberInit(*Fiber f) unsafe {
    f[0].ctx = efiCalloc(1, RT_JMPBUF);
}

fn ctxFiberCool(*Fiber f) unsafe {
    if !mem.isNull(f[0].stack) {
        // MAP_FIXED (0x10) inside existing VMA resets stack pages to demand-zero
        let _ = osmMmap(RT_STACK - RT_GUARD, 3, 0x32, core.bitcast<int>(mem.offset(f[0].stack, RT_GUARD)));
    }
    if f[0].started != 0 {
        core.atomicAdd(mem.addr(sched()[0].nwarm), -1);
        stackCooled(f);
    }
    f[0].started = 0;
    f[0].sp = mem.null<u8>();
}

fn ctxFiberTrim(*Fiber f) {}

fn ctxStacksReserved() : int unsafe { core.atomicLoad(mem.addr(osmStackSlabs()[0].mapped)) }

fn osmStackAlloc(*Fiber f) unsafe {
    let p = osmMmap(RT_STACK, 3, 0x22, 0);
    if mem.isNull(p) { efiFatal("scheduler: out of memory for fiber stack"); }
    core.atomicAdd(mem.addr(osmStackSlabs()[0].mapped), RT_STACK);
    f[0].guarded = 0;
    if osmMprotect(p, RT_GUARD, 0) == 0 { f[0].guarded = 1; }
    f[0].stack = p;
}

@noinline
fn ctxSwap(*u8 save, *u8 to) unsafe {
    if trapCapture(save) == i32(0) { trapResumeC(to, i32(1)); }
}

@noinline
fn ctxStart(*u8 save, *u8 stack) unsafe {
    if trapCapture(save) == i32(0) {
        osmCallOnStack(core.fnAddr(fiberMain), mem.null<u8>(), mem.offset(stack, RT_STACK));
        efiFatal("scheduler: fiberStart returned");
    }
}

fn ctxSwitchIn(*Worker w, *Fiber f) unsafe {
    if f[0].started != 0 {
        ctxSwap(w[0].ctx, f[0].ctx);
        return;
    }
    if mem.isNull(f[0].stack) { osmStackAlloc(f); }
    f[0].started = 1;
    core.atomicAdd(mem.addr(sched()[0].nwarm), 1);
    stackWarmed(f, RT_STACK_WARM);
    ctxStart(w[0].ctx, f[0].stack);
}

fn ctxCheck(*Fiber f) unsafe {
    if f[0].guarded != 0 || mem.isNull(f[0].stack) { return; }
    let w = mem.cast<int>(f[0].stack);
    var any = 0;
    var i = 0;
    while i < RT_CANARY_BYTES / 8 {
        any = any | w[i] | w[i + 1] | w[i + 2] | w[i + 3];
        i += 4;
    }
    if any != 0 { efiFatal("task stack overflow"); }
}

@noinline
fn ctxSwapOut(*Fiber f, *u8 to) unsafe {
    var int here = 0;
    f[0].sp = mem.cast<u8>(mem.addr(here));
    if trapCapture(f[0].ctx) == i32(0) { trapResumeC(to, i32(1)); }
}

fn ctxSwitchOut(*Worker w, *Fiber f) unsafe { ctxSwapOut(f, w[0].ctx); }

// ---------------------------------------------------------------- poller (futex)

struct OsmPollState {
    int seq;
    int active;
}

fn osmPollSt() : *OsmPollState unsafe { core.static<OsmPollState>("rt.osmpoll") }

fn pollNow(int fd, bool write) : bool { true }
fn pollArm(*PollDesc pd, bool write) {}
fn pollInit() {}

fn pollRegister(*PollDesc pd) : bool unsafe {
    core.atomicAdd(mem.addr(osmPollSt()[0].active), 1);
    true
}

fn pollDeregister(*PollDesc pd) unsafe {
    core.atomicAdd(mem.addr(osmPollSt()[0].active), -1);
}

fn pollWait(int timeoutNs) unsafe {
    let st = osmPollSt();
    let seq = core.atomicLoad(mem.addr(st[0].seq));
    var waitNs = timeoutNs;
    if waitNs < 0 { waitNs = 10000000; }
    // When descriptors are registered, wake periodically to re-check readiness
    if core.atomicLoad(mem.addr(st[0].active)) > 0 && waitNs > 2000000 {
        waitNs = 2000000;
    }
    if waitNs > 0 {
        let _ = osmFutexWait(mem.addr(st[0].seq), seq, waitNs);
    } else {
        sysYield();
    }
}

fn pollWake() unsafe {
    let st = osmPollSt();
    core.atomicAdd(mem.addr(st[0].seq), 1);
    let _ = osmFutexWake(mem.addr(st[0].seq), 1000000);
}
