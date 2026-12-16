// Scheduler pieces for OSMX: M:N fibers on OSMX OS threads (both x86-64
// and AArch64), using the PE/EFI runtime helpers __bi_setjmp, __bi_longjmp,
// and __bi_cpu_call_on_stack, with demand-paged fiber stacks via PROC_MMAP
// and a poller that waits in one of init's poll sets (VFS_EPOLL).

@cname("__bi_setjmp") extern c fn trapCapture(*u8 jb) : i32;
@cname("__bi_longjmp") extern c fn trapResumeC(*u8 jb, i32 v);
@cname("__bi_cpu_call_on_stack") unsafe extern c fn osmCallOnStack(*u8 f, *u8 arg, *u8 sp);

const RT_JMPBUF = 256;
const RT_TRAPBUF = 256;
const RT_GUARD = 4096;
const RT_CANARY_BYTES = 256;
const RT_STACK_WARM = 16384;

fn trapResume(*u8 ctx) unsafe { trapResumeC(ctx, i32(1)); }

// A descriptor's poller state: its entry in the poll set is init's
// (pollRegister); turn is the number's osmFdTurns when it was made, events
// what the entry asks for
struct PollOs {
    int turn;
    int events;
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

// ---------------------------------------------------------------- poller (init's poll set)

// Every descriptor a task waits on is an entry of one poll set of init's
// (VFS_EPOLL), edge-triggered, with its PollDesc as the entry's data, as
// the Linux poller does with epoll: a worker with nothing to run blocks in
// EPOLL_WAIT on the set, and init answers when an entry becomes ready
// (netd's sockets too: netd tells init). pollWake writes a byte to a pipe
// whose read end is in the set. No looks on a timer: an idle program
// costs nothing.
struct OsmPollState {
    int state;  // 0: no set yet, 2: being made, 1: made, -1: none (init has no poll sets)
    int ep;     // the poll set
    int rfd;    // the wake pipe's ends
    int wfd;
    int woken;  // atomic: a wake byte is in the pipe, not yet taken
    *int evs;   // EPOLL_WAIT's events, out of the IPC buffer (2 words each)
}

fn osmPollSt() : *OsmPollState unsafe { core.static<OsmPollState>("rt.osmpoll") }

const OSM_SLOT_VFS = 5;
const OSM_VFS_READ = 3;
const OSM_VFS_WRITE = 4;
const OSM_VFS_PIPE = 15;
const OSM_VFS_IOCTL = 16;
const OSM_VFS_POLL = 31;
const OSM_VFS_EPOLL = 43;
const OSM_EPOLL_CREATE = 1;
const OSM_EPOLL_CTL = 2;
const OSM_EPOLL_WAIT = 3;
const OSM_EPOLL_CTL_ADD = 1;
const OSM_EPOLL_CTL_DEL = 2;
const OSM_EPOLL_CTL_MOD = 3;
const OSM_EPOLL_ET = 0x80000000;
const OSM_EPOLL_CLOEXEC = 0x80000;
const OSM_EPOLL_MAX = 236;  // events one EPOLL_WAIT gives
const OSM_POLL_IN = 1;
const OSM_POLL_OUT = 4;
const OSM_POLL_ERR = 8;
const OSM_POLL_HUP = 16;
const OSM_POLL_MAX = 472;   // descriptors one VFS_POLL asks about
const OSM_IPC_BYTES_AT = 64;
const OSM_E_EXIST = 17;

// osmSlotCall: a call to the capability in slot with up to four words (or
// a message of nWords whose bytes the caller put in the IPC buffer) ->
// the reply's first word, -38 when the call itself failed
fn osmSlotCall(int slot, int label, int w0, int w1, int w2, int w3, int nWords, ref [4]int outMr) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64.wrap(OSM_SYS_CALL);
    r[1] = u64.wrap(slot);
    r[2] = u64.wrap((label << 16) | (nWords & 4095));
    r[3] = u64.wrap(w0);
    r[4] = u64.wrap(w1);
    r[5] = u64.wrap(w2);
    r[6] = u64.wrap(w3);
    osmRtSyscall(mem.addr(r[0]));
    for i in 0..4 { outMr[i] = core.bitcast<int>(r[3 + i]); }
    if core.bitcast<int>(r[0]) != 0 { return -38; }
    outMr[0]
}

// osmInitPoll: VFS_POLL on the n (fd, events) pairs at req (i32 each),
// waiting up to timeoutNs (-1: no limit, 0: a look); each pair's revents
// into rev (n i32). How many are ready, or -errno.
fn osmInitPoll(*i32 req, int n, int timeoutNs, *i32 rev) : int unsafe {
    let k = n < OSM_POLL_MAX ? n : OSM_POLL_MAX;
    let buf = mem.cast<i32>(core.bitcast<*u8>(osmIpcBufAddr() + OSM_IPC_BYTES_AT));
    var i = 0;
    while i < k * 2 {
        buf[i] = req[i];
        i += 1;
    }
    var [4]int mr = [0; 4];
    let rc = osmSlotCall(OSM_SLOT_VFS, OSM_VFS_POLL, timeoutNs, k, 0, 0, 8 + k, ref mr);
    i = 0;
    while i < k {
        rev[i] = rc < 0 ? i32(0) : buf[i];
        i += 1;
    }
    rc
}

// osmInitReady: whether init's descriptor fd can be read (write false) or
// written now, or has hit its end or an error; a descriptor init doesn't
// know (POLL_NVAL) counts as ready, so its caller tries it and sees why
fn osmInitReady(int fd, bool write, int timeoutNs) : bool unsafe {
    var [2]i32 req = [i32.wrap(fd), i32(write ? 4 : 1)];
    var [1]i32 rev = [i32(0)];
    let rc = osmInitPoll(mem.addr(req[0]), 1, timeoutNs, mem.addr(rev[0]));
    rc != 0 || rev[0] != i32(0)
}

// pollNow: whether fd can be read (write false) or written now, as init
// answers for every kind of descriptor
fn pollNow(int fd, bool write) : bool unsafe {
    if fd < 0 { return true; }
    osmInitReady(fd, write, 0)
}

// osmEpollCtl: EPOLL_CTL op on set ep for fd -> 0 or -errno
fn osmEpollCtl(int ep, int op, int fd, int events, int data) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64.wrap(OSM_SYS_CALL);
    r[1] = u64.wrap(OSM_SLOT_VFS);
    r[2] = u64.wrap((OSM_VFS_EPOLL << 16) | 6);
    r[3] = u64.wrap(OSM_EPOLL_CTL);
    r[4] = u64.wrap(ep);
    r[5] = u64.wrap(op);
    r[6] = u64.wrap(fd);
    r[7] = u64.wrap(events);
    r[8] = u64.wrap(data);
    osmRtSyscall(mem.addr(r[0]));
    if core.bitcast<int>(r[0]) != 0 { return -38; }
    core.bitcast<int>(r[3])
}

// osmPollSet: the poll set, made the first time it is wanted (with the
// wake pipe in it, its data 0); -1 when init makes none (an older init:
// pollRegister then refuses descriptors, whose callers poll themselves)
fn osmPollSet() : int unsafe {
    let st = osmPollSt();
    loop {
        let s = core.atomicLoad(mem.addr(st[0].state));
        if s == 1 { return st[0].ep; }
        if s < 0 { return -1; }
        if s == 0 && core.atomicCas(mem.addr(st[0].state), 0, 2) { break; }
        sysYield();
    }
    var [4]int mr = [0; 4];
    let ep = osmSlotCall(OSM_SLOT_VFS, OSM_VFS_EPOLL, OSM_EPOLL_CREATE, OSM_EPOLL_CLOEXEC, 0, 0, 2, ref mr);
    if ep < 0 {
        core.atomicStore(mem.addr(st[0].state), -1);
        return -1;
    }
    let rc = osmSlotCall(OSM_SLOT_VFS, OSM_VFS_PIPE, 0, 0, 0, 0, 0, ref mr);
    if rc != 0 {
        core.atomicStore(mem.addr(st[0].state), -1);
        return -1;
    }
    st[0].rfd = mr[1];
    st[0].wfd = mr[2];
    // the poller drains the pipe without waiting on it
    var [4]int imr = [0; 4];
    let _ = osmSlotCall(OSM_SLOT_VFS, OSM_VFS_IOCTL, st[0].rfd, 5, 1, 0, 3, ref imr);
    let _ = osmEpollCtl(ep, OSM_EPOLL_CTL_ADD, st[0].rfd, OSM_POLL_IN, 0);
    st[0].evs = mem.cast<int>(efiCalloc(OSM_EPOLL_MAX * 2, 8));
    st[0].ep = ep;
    core.atomicStore(mem.addr(st[0].state), 1);
    ep
}

// osmPollWants is what pd's entry asks for: input always, room to write
// only while a task waits for it (a socket can write nearly always, and
// init would report that edge again on every turn of the network, waking
// the poller of an idle program)
fn osmPollWants(*PollDesc pd) : int unsafe {
    let out = mem.isNull(pd[0].wq.head) ? 0 : OSM_POLL_OUT;
    OSM_POLL_IN | out | OSM_EPOLL_ET
}

// pollArm runs with pd's lock held, as its waiter parks: the descriptor is
// in the poll set already (pollRegister), and init reports its next edge.
// The entry changes when what it asks for does (a writer waits, or none is
// left), and goes in again when its number turned since it was made
// (closed by a path that skipped pollClose, so init dropped it, and given
// out again).
fn pollArm(*PollDesc pd, bool write) unsafe {
    if osmFdTurns(pd[0].fd) != pd[0].os.turn {
        let _ = pollRegister(pd);
        return;
    }
    let ev = osmPollWants(pd);
    if ev == pd[0].os.events { return; }
    let ep = osmPollSet();
    if ep < 0 { return; }
    let data = ptrBits(mem.cast<u8>(pd));
    if osmEpollCtl(ep, OSM_EPOLL_CTL_MOD, pd[0].fd, ev, data) == 0 { pd[0].os.events = ev; }
}

// pollInit makes the poll set as the scheduler starts, before any worker
// can wait in it or wake one there
fn pollInit() unsafe { let _ = osmPollSet(); }

fn pollRegister(*PollDesc pd) : bool unsafe {
    let ep = osmPollSet();
    if ep < 0 { return false; }
    let ev = osmPollWants(pd);
    let data = ptrBits(mem.cast<u8>(pd));
    pd[0].os.turn = osmFdTurns(pd[0].fd);
    pd[0].os.events = ev;
    var rc = osmEpollCtl(ep, OSM_EPOLL_CTL_ADD, pd[0].fd, ev, data);
    // the descriptor's entry outlived its record (closed without
    // pollClose, its number given out again by a dup): this record's now
    if rc == -OSM_E_EXIST { rc = osmEpollCtl(ep, OSM_EPOLL_CTL_MOD, pd[0].fd, ev, data); }
    rc == 0
}

fn pollDeregister(*PollDesc pd) unsafe {
    let ep = osmPollSet();
    if ep >= 0 { let _ = osmEpollCtl(ep, OSM_EPOLL_CTL_DEL, pd[0].fd, 0, 0); }
}

// pollWait waits up to timeoutNs (-1: no limit) in the poll set, and wakes
// the tasks waiting on the descriptors it reports
fn pollWait(int timeoutNs) unsafe {
    let st = osmPollSt();
    let ep = osmPollSet();
    if ep < 0 {
        // init makes no poll sets: only the time to wait, which pollWake
        // can't cut short, so not long
        if timeoutNs != 0 { sleepRaw(timeoutNs < 0 || timeoutNs > 10000000 ? 10000000 : timeoutNs); }
        return;
    }
    var [4]int mr = [0; 4];
    let n = osmSlotCall(OSM_SLOT_VFS, OSM_VFS_EPOLL, OSM_EPOLL_WAIT, ep, OSM_EPOLL_MAX, timeoutNs < 0 ? -1 : timeoutNs, 4, ref mr);
    if n < 0 {
        // init refused the wait: not a loop at full speed
        if timeoutNs != 0 { sleepRaw(1000000); }
        return;
    }
    let k = n < OSM_EPOLL_MAX ? n : OSM_EPOLL_MAX;
    // the events out of the IPC buffer first: a wake below writes there
    let src = mem.cast<int>(core.bitcast<*u8>(osmIpcBufAddr() + OSM_IPC_BYTES_AT));
    let evs = st[0].evs;
    var i = 0;
    while i < k * 2 {
        evs[i] = src[i];
        i += 1;
    }
    i = 0;
    while i < k {
        // an event: revents (i32), fd (i32), data (i64)
        let ev = evs[i * 2] & 0xffffffff;
        let data = evs[i * 2 + 1];
        if data == 0 {
            // the wake byte, then the flag: while it is set no other byte
            // is written, so none is taken here unseen
            var [4]int rmr = [0; 4];
            let _ = osmSlotCall(OSM_SLOT_VFS, OSM_VFS_READ, st[0].rfd, 64, 0, 0, 2, ref rmr);
            core.atomicStore(mem.addr(st[0].woken), 0);
        } else {
            let bad = (ev & (OSM_POLL_ERR | OSM_POLL_HUP)) != 0;
            pollNotify(mem.cast<PollDesc>(bitsPtr(data)), bad || (ev & OSM_POLL_IN) != 0, bad || (ev & OSM_POLL_OUT) != 0);
        }
        i += 1;
    }
}

// pollWake ends a worker's wait in the poll set (soon after, when none
// waits there: its next wait returns at once)
fn pollWake() unsafe {
    let st = osmPollSt();
    if core.atomicLoad(mem.addr(st[0].state)) != 1 { return; }
    if !core.atomicCas(mem.addr(st[0].woken), 0, 1) { return; }
    // the byte goes in the IPC buffer, whose word there the caller may
    // still be reading (a reply's bytes): kept, and put back
    let buf = mem.cast<int>(core.bitcast<*u8>(osmIpcBufAddr() + OSM_IPC_BYTES_AT));
    let kept = buf[0];
    buf[0] = 1;
    var [4]int mr = [0; 4];
    let _ = osmSlotCall(OSM_SLOT_VFS, OSM_VFS_WRITE, st[0].wfd, 1, 0, 0, 9, ref mr);
    buf[0] = kept;
}
