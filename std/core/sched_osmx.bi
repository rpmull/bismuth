// Scheduler pieces for OSMX: M:N fibers on OSMX OS threads (both x86-64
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

// A descriptor's poller state. OSMX can't say when a netd socket becomes
// ready, so a task that waits on one parks with its descriptor armed and
// the poller wakes it to try again: soon at first, then less often as the
// wait goes on (osmPollInterval), so an idle server costs little.
struct PollOs {
    int armR;    // a reader or writer waits
    int armW;
    int since;   // when this wait began (nowNanos)
    int last;    // when the poller last woke it to retry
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

// netd's sockets (std/net/net_osmx.bi) are numbered from here; below are
// init's descriptors, whose calls wait by themselves
const OSM_POLL_SOCK_BASE = 10000;

// pollNow: a socket's readiness is learnt only by trying it again, which
// the caller has just done; anything else is never waited on here
fn pollNow(int fd, bool write) : bool { fd < OSM_POLL_SOCK_BASE }

// pollArm runs with pd's lock held, as its waiter parks
fn pollArm(*PollDesc pd, bool write) unsafe {
    let now = nowNanos();
    // a waiter back within 5 ms of the poller's wake still waits for the
    // same thing: its wait goes on, and backs off
    if pd[0].os.armR == 0 && pd[0].os.armW == 0 && now - pd[0].os.last > 5000000 {
        pd[0].os.since = now;
    }
    if write { pd[0].os.armW = 1; } else { pd[0].os.armR = 1; }
    // a poller blocked for longer than this wait's first look should look
    if core.atomicLoad(mem.addr(sched()[0].pollBlocked)) != 0 { pollWake(); }
}

fn pollInit() {}

fn osmPollInterval(int waited) : int {
    if waited < 20000000 { return 1000000; }
    if waited < 200000000 { return 4000000; }
    16000000
}

// osmPollScan returns when the next armed descriptor is due a look (0:
// none armed); with fire, it first wakes those due by now to retry.
fn osmPollScan(int now, bool fire) : int unsafe {
    let t = pollTable();
    var due = 0;
    spinLock(mem.addr(t[0].lock));
    var i = 0;
    while i < t[0].cap {
        if t[0].keys[i] != 0 {
            let pd = mem.cast<PollDesc>(bitsPtr(t[0].vals[i]));
            spinLock(mem.addr(pd[0].lock));
            let r = pd[0].os.armR != 0;
            let w = pd[0].os.armW != 0;
            if r || w {
                let from = pd[0].os.last > pd[0].os.since ? pd[0].os.last : pd[0].os.since;
                let at = from + osmPollInterval(now - pd[0].os.since);
                if fire && at <= now {
                    pd[0].os.armR = 0;
                    pd[0].os.armW = 0;
                    pd[0].os.last = now;
                    spinUnlock(mem.addr(pd[0].lock));
                    pollNotify(pd, r, w);
                } else {
                    spinUnlock(mem.addr(pd[0].lock));
                    if due == 0 || at < due { due = at; }
                }
            } else {
                spinUnlock(mem.addr(pd[0].lock));
            }
        }
        i += 1;
    }
    spinUnlock(mem.addr(t[0].lock));
    due
}

fn pollRegister(*PollDesc pd) : bool unsafe {
    pd[0].os = PollOs { armR: 0, armW: 0, since: 0, last: 0 };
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
    // until the next armed socket is due a look (pollArm wakes this wait
    // for a socket armed meanwhile)
    let now = nowNanos();
    let due = osmPollScan(now, false);
    if due != 0 && due - now < waitNs { waitNs = due > now ? due - now : 0; }
    if waitNs > 0 {
        let _ = osmFutexWait(mem.addr(st[0].seq), seq, waitNs);
    } else {
        sysYield();
    }
    let _ = osmPollScan(nowNanos(), true);
}

fn pollWake() unsafe {
    let st = osmPollSt();
    core.atomicAdd(mem.addr(st[0].seq), 1);
    let _ = osmFutexWake(mem.addr(st[0].seq), 1000000);
}
