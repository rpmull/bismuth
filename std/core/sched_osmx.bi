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

// A descriptor's poller state. init's descriptors are watched by a helper
// thread (osmInitPollMain below). OSMX can't say when a netd socket becomes
// ready, so a task that waits on one parks with its descriptor armed and
// the poller wakes it to try again: soon at first, then less often as the
// wait goes on (osmPollInterval), so an idle server costs little.
struct PollOs {
    int armR;    // a reader or writer waits
    int armW;
    int since;   // when this wait began (nowNanos)
    int last;    // when the poller last woke it to retry
    int n0;      // netd's bumps when it last tried (osmPollBumps)
    int soon;    // 1: look at once: netd bumped since it last tried, or init said it is ready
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
    int word;    // where the poller waits (osmPollUseWord); 0: seq
    int useWord; // 1 once netd bumps it
    int seen;    // netd's bumps when every armed socket last looked
}

// The word counts two things in one atomic add, so the poller tells them
// apart exactly: netd adds 1 for a socket that became ready, pollWake adds
// 1 + 2^32. Both change its low half, which is what the futex compares, so
// neither is missed; netd's own count is the low half less the high one
const OSM_POLL_OWN = 4294967297;

fn osmPollBumps(int v) : int { ((v & 0xffffffff) - ((v >> 32) & 0xffffffff)) & 0xffffffff }

// osmPollNotified: netd tells this process of its sockets' readiness, so an
// armed socket needs no regular looks
fn osmPollNotified() : bool unsafe { core.atomicLoad(mem.addr(osmPollSt()[0].useWord)) != 0 }

fn osmPollSt() : *OsmPollState unsafe { core.static<OsmPollState>("rt.osmpoll") }

// osmPollWord: the futex word the poller waits on, and pollWake bumps
fn osmPollWord() : *int unsafe {
    let st = osmPollSt();
    let w = core.atomicLoad(mem.addr(st[0].word));
    w != 0 ? core.bitcast<*int>(w) : mem.addr(st[0].seq)
}

// osmPollUseWord: the poller waits on the word at va from now on: a word in
// memory netd shares, which netd bumps when one of this process's sockets
// becomes ready (NET_SOCK_NOTIFY, std/net/net_osmx.bi), so a waiting task
// wakes as its data comes rather than at its next look
// (0: back to its own word, regular looks again: netd no longer tells)
fn osmPollUseWord(int va) unsafe {
    let st = osmPollSt();
    core.atomicStore(mem.addr(st[0].word), va);
    if va != 0 { core.atomicStore(mem.addr(st[0].seen), osmPollBumps(core.atomicLoad(core.bitcast<*int>(va)))); }
    core.atomicStore(mem.addr(st[0].useWord), va != 0 ? 1 : 0);
    if va != 0 {
        let _ = osmFutexWake(core.bitcast<*int>(va), 1000000);
    }
    // a poller asleep on the old word looks again
    core.atomicAdd(mem.addr(st[0].seq), 1);
    let _ = osmFutexWake(mem.addr(st[0].seq), 1000000);
}

// netd's sockets (std/net/net_osmx.bi) are numbered from here; below are
// init's descriptors (pipes, ptys, AF_UNIX sockets), whose readiness init
// answers with VFS_POLL
const OSM_POLL_SOCK_BASE = 10000;

const OSM_SLOT_VFS = 5;
const OSM_VFS_READ = 3;
const OSM_VFS_WRITE = 4;
const OSM_VFS_PIPE = 15;
const OSM_VFS_IOCTL = 16;
const OSM_VFS_POLL = 31;
const OSM_POLL_MAX = 472;  // descriptors one VFS_POLL asks about
const OSM_IPC_BYTES_AT = 64;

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

// pollNow: init's descriptors are asked; a netd socket's readiness is
// learnt only by trying it again, which the caller has just done
fn pollNow(int fd, bool write) : bool unsafe {
    if fd < 0 { return true; }
    if fd < OSM_POLL_SOCK_BASE { return osmInitReady(fd, write, 0); }
    false
}

// A task that waits on one of init's descriptors parks with it armed. A
// helper thread (osmInitPollMain) waits in VFS_POLL on every armed one and
// marks those init reports ready (soon) for the poller, which it wakes;
// the poller wakes their tasks. A descriptor armed while the helper waits
// already gets a byte in its wake pipe, which ends that wait so it asks
// again with the new one. No looks on a timer: an idle task costs nothing.
struct OsmInitPollState {
    int state;     // 0: no helper yet, 2: starting, 1: running, -1: none (no pipe)
    int rfd;       // the wake pipe's ends
    int wfd;
    int signalled; // 1: a wake byte is in the pipe, not yet drained
}

fn osmInitPollSt() : *OsmInitPollState unsafe { core.static<OsmInitPollState>("rt.osminitpoll") }

// osmInitHelped: init's armed descriptors are watched by the helper (else
// the poller looks at them now and then, as at netd's)
fn osmInitHelped() : bool unsafe { core.atomicLoad(mem.addr(osmInitPollSt()[0].state)) > 0 }

// osmInitKick: a descriptor was armed: the helper asks init about it too
fn osmInitKick() unsafe {
    let st = osmInitPollSt();
    let s = core.atomicLoad(mem.addr(st[0].state));
    if s == 0 {
        if core.atomicCas(mem.addr(st[0].state), 0, 2) {
            var [4]int mr = [0; 4];
            let rc = osmSlotCall(OSM_SLOT_VFS, OSM_VFS_PIPE, 0, 0, 0, 0, 0, ref mr);
            if rc != 0 {
                core.atomicStore(mem.addr(st[0].state), -1);
                return;
            }
            st[0].rfd = mr[1];
            st[0].wfd = mr[2];
            // the helper drains the pipe without waiting on it
            var [4]int imr = [0; 4];
            let _ = osmSlotCall(OSM_SLOT_VFS, OSM_VFS_IOCTL, mr[1], 5, 1, 0, 3, ref imr);
            core.atomicStore(mem.addr(st[0].state), 1);
            // its first look sees every descriptor armed so far
            threadStart(5, mem.null<u8>());
        }
        return;
    }
    if s != 1 { return; }
    if !core.atomicCas(mem.addr(st[0].signalled), 0, 1) { return; }
    let buf = core.bitcast<*u8>(osmIpcBufAddr() + OSM_IPC_BYTES_AT);
    buf[0] = u8(1);
    var [4]int mr = [0; 4];
    let _ = osmSlotCall(OSM_SLOT_VFS, OSM_VFS_WRITE, st[0].wfd, 1, 0, 0, 9, ref mr);
}

// osmInitPollMain is the helper thread's body
fn osmInitPollMain(*u8 arg) : int unsafe {
    let st = osmInitPollSt();
    let t = pollTable();
    let req = mem.cast<i32>(efiCalloc(OSM_POLL_MAX * 2, 4));
    let rev = mem.cast<i32>(efiCalloc(OSM_POLL_MAX, 4));
    loop {
        req[0] = i32.wrap(st[0].rfd);
        req[1] = i32(1);
        var n = 1;
        spinLock(mem.addr(t[0].lock));
        var i = 0;
        while i < t[0].cap && n < OSM_POLL_MAX {
            if t[0].keys[i] != 0 {
                let pd = mem.cast<PollDesc>(bitsPtr(t[0].vals[i]));
                spinLock(mem.addr(pd[0].lock));
                let fd = pd[0].fd;
                if fd >= 0 && fd < OSM_POLL_SOCK_BASE && pd[0].os.soon == 0 && (pd[0].os.armR != 0 || pd[0].os.armW != 0) {
                    req[n * 2] = i32.wrap(fd);
                    req[n * 2 + 1] = i32((pd[0].os.armR != 0 ? 1 : 0) | (pd[0].os.armW != 0 ? 4 : 0));
                    n += 1;
                }
                spinUnlock(mem.addr(pd[0].lock));
            }
            i += 1;
        }
        spinUnlock(mem.addr(t[0].lock));
        let rc = osmInitPoll(req, n, -1, rev);
        if rc < 0 {
            // init refused the poll: not a loop at full speed
            sleepRaw(10000000);
            continue;
        }
        if rev[0] != i32(0) {
            // the one byte there, then the flag: while it is set no other
            // byte is written, so none is taken here unseen, and a
            // descriptor armed after the store writes one again (one armed
            // before it is in the next look)
            var [4]int mr = [0; 4];
            let _ = osmSlotCall(OSM_SLOT_VFS, OSM_VFS_READ, st[0].rfd, 64, 0, 0, 2, ref mr);
            core.atomicStore(mem.addr(st[0].signalled), 0);
        }
        var any = false;
        var k = 1;
        while k < n {
            if rev[k] != i32(0) {
                spinLock(mem.addr(t[0].lock));
                let at = pdFind(t, int(req[k * 2]));
                if at >= 0 {
                    let pd = mem.cast<PollDesc>(bitsPtr(t[0].vals[at]));
                    spinLock(mem.addr(pd[0].lock));
                    if pd[0].os.armR != 0 || pd[0].os.armW != 0 {
                        pd[0].os.soon = 1;
                        any = true;
                    }
                    spinUnlock(mem.addr(pd[0].lock));
                }
                spinUnlock(mem.addr(t[0].lock));
            }
            k += 1;
        }
        if any { pollWake(); }
    }
    0
}

// pollArm runs with pd's lock held, as its waiter parks
fn pollArm(*PollDesc pd, bool write) unsafe {
    let now = nowNanos();
    let fd = pd[0].fd;
    if fd >= 0 && fd < OSM_POLL_SOCK_BASE {
        if pd[0].os.armR == 0 && pd[0].os.armW == 0 { pd[0].os.since = now; }
        if write { pd[0].os.armW = 1; } else { pd[0].os.armR = 1; }
        osmInitKick();
        return;
    }
    // a waiter back within 5 ms of the poller's wake still waits for the
    // same thing: its wait goes on, and backs off
    if pd[0].os.armR == 0 && pd[0].os.armW == 0 && now - pd[0].os.last > 5000000 {
        pd[0].os.since = now;
    }
    if write { pd[0].os.armW = 1; } else { pd[0].os.armR = 1; }
    // netd bumped since this socket's last try (data that came between its
    // try and now, perhaps): the poller looks at once rather than waiting
    // on a bump already spent
    let n = osmPollBumps(core.atomicLoad(osmPollWord()));
    if osmPollNotified() && n != pd[0].os.n0 {
        pd[0].os.soon = 1;
        pd[0].os.n0 = n;
        pollWake();
        return;
    }
    pd[0].os.n0 = n;
    // a poller blocked for longer than this wait's first look should look
    if core.atomicLoad(mem.addr(sched()[0].pollBlocked)) != 0 { pollWake(); }
}

fn pollInit() {}

fn osmPollInterval(int waited) : int unsafe {
    // netd wakes the poller when a socket is ready: a look now and then in
    // case, no more
    if osmPollNotified() { return 250000000; }
    if waited < 20000000 { return 1000000; }
    if waited < 200000000 { return 4000000; }
    16000000
}

// osmPollScan returns when the next armed descriptor is due a look (0:
// none armed); with fire, it first wakes those due by now to retry (with
// all, every armed one: netd said one of them is ready).
fn osmPollScan(int now, bool fire, bool all) : int unsafe {
    let t = pollTable();
    var due = 0;
    let n = osmPollBumps(core.atomicLoad(osmPollWord()));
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
                // init's descriptors are due only when the helper saw them ready
                let helped = pd[0].fd >= 0 && pd[0].fd < OSM_POLL_SOCK_BASE && osmInitHelped();
                let at = helped ? 9223372036854775807 : from + osmPollInterval(now - pd[0].os.since);
                let soon = pd[0].os.soon != 0;
                if fire && (all || soon || at <= now) {
                    pd[0].os.armR = 0;
                    pd[0].os.armW = 0;
                    pd[0].os.soon = 0;
                    pd[0].os.n0 = n;
                    pd[0].os.last = now;
                    spinUnlock(mem.addr(pd[0].lock));
                    pollNotify(pd, r, w);
                } else {
                    spinUnlock(mem.addr(pd[0].lock));
                    let at2 = soon ? now : at;
                    if (soon || !helped) && (due == 0 || at2 < due) { due = at2; }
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
    pd[0].os = PollOs { armR: 0, armW: 0, since: 0, last: 0, n0: osmPollBumps(core.atomicLoad(osmPollWord())), soon: 0 };
    core.atomicAdd(mem.addr(osmPollSt()[0].active), 1);
    true
}

fn pollDeregister(*PollDesc pd) unsafe {
    core.atomicAdd(mem.addr(osmPollSt()[0].active), -1);
}

fn pollWait(int timeoutNs) unsafe {
    let st = osmPollSt();
    let wp = osmPollWord();
    let seq = core.atomicLoad(wp);
    // netd bumped while no worker waited here (running tasks, say): every
    // armed socket looks now, not after a wait for a bump already made
    let seen = core.atomicLoad(mem.addr(st[0].seen));
    if osmPollBumps(seq) != seen {
        core.atomicStore(mem.addr(st[0].seen), osmPollBumps(seq));
        let _ = osmPollScan(nowNanos(), true, true);
        return;
    }
    var waitNs = timeoutNs;
    if waitNs < 0 { waitNs = 10000000; }
    // until the next armed socket is due a look (pollArm wakes this wait
    // for a socket armed meanwhile)
    let now = nowNanos();
    let due = osmPollScan(now, false, false);
    if due != 0 && due - now < waitNs { waitNs = due > now ? due - now : 0; }
    if waitNs > 0 {
        let _ = osmFutexWait(wp, seq, waitNs);
    } else {
        sysYield();
    }
    // netd bumped: every armed socket looks again now (pollWake's own
    // bumps, for a socket armed meanwhile, wake only those due)
    let v = osmPollBumps(core.atomicLoad(wp));
    let all = v != osmPollBumps(seq);
    if all { core.atomicStore(mem.addr(st[0].seen), v); }
    let _ = osmPollScan(nowNanos(), true, all);
}

fn pollWake() unsafe {
    let wp = osmPollWord();
    core.atomicAdd(wp, OSM_POLL_OWN);
    let _ = osmFutexWake(wp, 1000000);
}
