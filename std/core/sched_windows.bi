// The scheduler on Windows. Fibers are the OS's own (CreateFiberEx,
// SwitchToFiber), which keep the thread's stack bounds right for stack
// probes and exceptions. Sockets are polled the way mio and wepoll do it:
// a poll request on the AFD driver (\Device\Afd, under Winsock) per
// waiting socket, completed through one I/O completion port, which a
// waiting worker reads with GetQueuedCompletionStatusEx.

@link("kernel32") extern c fn ConvertThreadToFiberEx(*u8 param, u32 flags) : *u8;
@link("kernel32") extern c fn ConvertFiberToThread() : i32;
@link("kernel32") extern c fn CreateFiberEx(u64 commit, u64 reserve, u32 flags, *u8 start, *u8 param) : *u8;
@link("kernel32") extern c fn SwitchToFiber(*u8 fiber);
@link("kernel32") extern c fn DeleteFiber(*u8 fiber);
@link("kernel32") @cname("VirtualQuery") extern c fn rtVirtualQuery(*u8 addr, *u8 info, u64 len) : u64;
@link("kernel32") @cname("DiscardVirtualMemory") extern c fn rtDiscardVirtualMemory(*u8 addr, u64 size) : u32;
@link("kernel32") @cname("K32QueryWorkingSetEx") extern c fn rtQueryWorkingSetEx(*u8 process, *u8 info, u32 size) : i32;
@link("kernel32") extern c fn CreateIoCompletionPort(*u8 file, *u8 port, u64 key, u32 threads) : *u8;
@link("kernel32") extern c fn GetQueuedCompletionStatusEx(*u8 port, *u8 entries, u32 count, *u32 removed, u32 ms, i32 alertable) : i32;
@link("kernel32") extern c fn PostQueuedCompletionStatus(*u8 port, u32 bytes, u64 key, *u8 ov) : i32;
@link("kernel32") extern c fn SetFileCompletionNotificationModes(*u8 file, u8 flags) : i32;
@link("ntdll") extern c fn NtCreateFile(**u8 h, u32 access, *u8 attrs, *u8 iosb, *u8 alloc, u32 fattrs, u32 share, u32 disp, u32 opts, *u8 ea, u32 ealen) : i32;
@link("ntdll") extern c fn NtDeviceIoControlFile(*u8 file, *u8 event, *u8 apc, *u8 apcCtx, *u8 iosb, u32 code, *u8 inb, u32 inLen, *u8 outb, u32 outLen) : i32;
@link("ntdll") extern c fn NtCancelIoFileEx(*u8 file, *u8 req, *u8 iosb) : i32;
@link("ws2_32") extern c fn WSAIoctl(u64 s, u32 code, *u8 inb, u32 inLen, *u8 outb, u32 outLen, *u32 got, *u8 ov, *u8 done) : i32;

// trapCapture and trapResume are panicTrap's register save and its jump
// back: RtlCaptureContext and RtlRestoreContext without an exception
// record, which restore the whole CONTEXT (1232 bytes, 16-byte aligned)
// and unwind nothing. ucrt's longjmp would unwind with the frames' SEH
// tables instead.
@link("ntdll") @cname("RtlCaptureContext") extern c fn trapCapture(*u8 ctx);
@link("ntdll") extern c fn RtlRestoreContext(*u8 ctx, *u8 exceptionRecord);

const RT_TRAPBUF = 1248; // CONTEXT, 16-byte aligned in it

fn trapResume(*u8 ctx) unsafe { RtlRestoreContext(ctx, mem.null<u8>()); }

const STATUS_PENDING = 259;
const STATUS_CANCELLED = -1073741536;
const IOCTL_AFD_POLL = 73764;
const AFD_POLL_RECEIVE = 1;
const AFD_POLL_SEND = 4;
const AFD_POLL_DISCONNECT = 8;
const AFD_POLL_ABORT = 16;
const AFD_POLL_LOCAL_CLOSE = 32;
const AFD_POLL_ACCEPT = 128;
const AFD_POLL_CONNECT_FAIL = 256;
const AFD_READ = 409;  // RECEIVE | DISCONNECT | ABORT | ACCEPT | CONNECT_FAIL
const AFD_WRITE = 276; // SEND | ABORT | CONNECT_FAIL
const SIO_BASE_HANDLE = 1207959586;
const SIO_BSP_HANDLE_POLL = 1207959581;
const RT_EVENTS = 128;

// PollOs is a socket's AFD state: its base provider handle and the poll
// request in flight (an AfdOp, as int bits; 0 for none).
struct PollOs {
    int base;
    int pending;
    int events;
    int gen;
}

// AfdOp is one poll request; its address is the completion's context.
struct AfdOp {
    *PollDesc pd;
    int gen;
    [2]int iosb;
    [4]int info;
}

struct PollState {
    *u8 port;
    *u8 afd;
    *u8 entries;
    int woken;
}

fn pollState() : *PollState unsafe { core.static<PollState>("rt.pollstate") }

// ---------------------------------------------------------------- fibers

export c fn bicFiberStart(*u8 arg) unsafe { fiberMain(); }

fn ctxWorkerInit(*Worker w) {}

fn ctxThreadInit(*Worker w) unsafe {
    w[0].ctx = ConvertThreadToFiberEx(mem.null<u8>(), 1); // FIBER_FLAG_FLOAT_SWITCH
    if mem.isNull(w[0].ctx) { panic("scheduler: ConvertThreadToFiberEx failed"); }
}

// ctxThreadExit undoes ctxThreadInit before a retired worker's thread ends
// (it runs on the thread's own fiber, which ConvertFiberToThread frees).
fn ctxThreadExit(*Worker w) unsafe {
    ConvertFiberToThread();
    w[0].ctx = mem.null<u8>();
}

fn ctxFiberInit(*Fiber f) {}

// RT_STACK_WARM is what rtStackBytesCommitted counts for a stack started
// and not measured yet: what CreateFiberEx commits at first (more as the
// stack grows); fibersTrim measures it (ctxFiberTrim).
const RT_STACK_WARM = 65536;

// ctxStacksReserved is the address space the OS fibers reserve for their
// stacks: RT_STACK each, until ctxFiberCool deletes one.
fn ctxStacksReserved() : int unsafe { rtStacksWarm() * RT_STACK }

fn ctxSwitchIn(*Worker w, *Fiber f) unsafe {
    if mem.isNull(f[0].ctx) {
        // 64 KB committed, RT_STACK reserved, with a guard page below
        f[0].ctx = CreateFiberEx(65536, u64(RT_STACK), 1, core.fnAddr(bicFiberStart), mem.null<u8>());
        if mem.isNull(f[0].ctx) { panic("scheduler: out of memory for a task's stack"); }
        core.atomicAdd(mem.addr(sched()[0].nwarm), 1);
        stackWarmed(f, RT_STACK_WARM);
    }
    f[0].started = 1;
    SwitchToFiber(f[0].ctx);
}

fn ctxSwitchOut(*Worker w, *Fiber f) unsafe {
    ctxNoteSp(f);
    SwitchToFiber(w[0].ctx);
}

// ctxNoteSp notes in f.sp the address of a frame just below the caller's,
// as deep as SwitchToFiber's, called right after it from the same frame:
// the fiber resumes in SwitchToFiber and returns to that caller, so
// nothing it will use lies more than those frames' size below sp
// (fibersTrim keeps RT_TRIM_MARGIN).
@noinline
fn ctxNoteSp(*Fiber f) unsafe {
    var int here = 0;
    f[0].sp = mem.cast<u8>(mem.addr(here));
}

// ctxFiberTrim gives back the pages of f's stack below where it switched
// out, less RT_TRIM_MARGIN, and measures the stack. A Windows stack is a
// reservation committed from its top down as it grows, with a guard page
// below the committed part that the system moves down, and it never
// shrinks. VirtualQuery describes a run of like pages from the page that
// holds the address asked about upward, so asked about sp it gives the
// stack's top (where the run ends), and the committed part's bottom is
// found going up from the reservation's start: past the part only
// reserved and the guard page, the first committed read-write run.
// QueryWorkingSetEx then says which pages of that part are resident: the
// deepest is how deep the stack has gone since its last trim, and the
// rest what it holds, as mincore does on Linux and macOS. The pages below
// the cut are discarded (DiscardVirtualMemory: out of the working set,
// contents dropped) but stay committed, so the guard page and the
// stack's limits stay as the system keeps them; the commit charge is not
// lowered. Called with f's trimming set while f is parked or pooled
// (fibersTrim, which says why it is safe).
fn ctxFiberTrim(*Fiber f) unsafe {
    if mem.isNull(f[0].ctx) || mem.isNull(f[0].sp) { return; }
    // MEMORY_BASIC_INFORMATION: BaseAddress, AllocationBase,
    // AllocationProtect (and PartitionId), RegionSize, State and Protect,
    // Type
    var [6]int mbi;
    let info = mem.cast<u8>(mem.addr(mbi));
    if rtVirtualQuery(f[0].sp, info, 48) == 0 || !winCommittedRw(mbi[4]) { return; }
    let top = mbi[0] + mbi[3];
    let alloc = mbi[1];
    var bottom = -1;
    var a = alloc;
    var steps = 0;
    while a < top && steps < 16 {
        if rtVirtualQuery(bitsPtr(a), info, 48) == 0 || mbi[1] != alloc { break; }
        if winCommittedRw(mbi[4]) {
            bottom = mbi[0];
            break;
        }
        a = mbi[0] + mbi[3];
        steps += 1;
    }
    let n = (top - bottom) / 4096;
    if bottom < 0 || n <= 0 || n > 256 { return; }
    let cut = (core.bitcast<int>(f[0].sp) - RT_TRIM_MARGIN) & (0 - 4096);
    // PSAPI_WORKING_SET_EX_INFORMATION: the page's address, then its
    // attributes (bit 0: resident), for each page from the bottom up
    var [512]int ws;
    var i = 0;
    while i < n {
        ws[2 * i] = bottom + i * 4096;
        ws[2 * i + 1] = 0;
        i += 1;
    }
    if rtQueryWorkingSetEx(bitsPtr(-1), mem.cast<u8>(mem.addr(ws)), u32.wrap(n * 16)) == 0 {
        // no figures for the pages: count the committed part as held, and
        // what is discarded of it as given back
        var gone = 0;
        if cut > bottom && rtDiscardVirtualMemory(bitsPtr(bottom), u64.wrap(cut - bottom)) == 0 { gone = cut - bottom; }
        fiberMeasured(f, top - bottom - gone, top - bottom, gone);
        return;
    }
    var deepest = -1;
    var resident = 0;
    var below = 0;
    i = 0;
    while i < n {
        if (ws[2 * i + 1] & 1) != 0 {
            if deepest < 0 { deepest = i; }
            resident += 1;
            if bottom + i * 4096 < cut { below += 1; }
        }
        i += 1;
    }
    var gone = 0;
    if below > 0 && cut > bottom && rtDiscardVirtualMemory(bitsPtr(bottom), u64.wrap(cut - bottom)) == 0 { gone = below * 4096; }
    let depth = deepest < 0 ? 0 : top - (bottom + deepest * 4096);
    fiberMeasured(f, resident * 4096 - gone, depth, gone);
}

// winCommittedRw reports whether the State and Protect word of a
// MEMORY_BASIC_INFORMATION is MEM_COMMIT and PAGE_READWRITE, with no
// PAGE_GUARD.
fn winCommittedRw(int stateProtect) : bool { (stateProtect & 0xFFFFFFFF) == 4096 && ((stateProtect >> 32) & 0xFFFFFFFF) == 4 }

// ctxFiberCool deletes an idle fiber (and so its stack); it is created
// again when next used. A fiber holds no heap of its own: its tasks
// allocate from the heap of the thread they run on (heapTlsGet).
fn ctxFiberCool(*Fiber f) unsafe {
    if !mem.isNull(f[0].ctx) {
        DeleteFiber(f[0].ctx);
        f[0].ctx = mem.null<u8>();
        core.atomicAdd(mem.addr(sched()[0].nwarm), -1);
        stackCooled(f);
    }
    f[0].started = 0;
    f[0].sp = mem.null<u8>();
}

fn ctxCheck(*Fiber f) {}

// ---------------------------------------------------------------- poller

fn pollInit() unsafe {
    let ps = pollState();
    ps[0].port = CreateIoCompletionPort(bitsPtr(-1), mem.null<u8>(), 0, 0);
    if mem.isNull(ps[0].port) { panic("scheduler: CreateIoCompletionPort failed"); }
    ps[0].entries = calloc(RT_EVENTS, 32);
    // \Device\Afd\Bismuth as a UNICODE_STRING inside OBJECT_ATTRIBUTES
    let name = "\\Device\\Afd\\Bismuth";
    let wname = mem.cast<u16>(calloc(name.len() + 1, 2));
    var i = 0;
    while i < name.len() {
        wname[i] = u16(name.byteAt(i));
        i += 1;
    }
    var [2]int us;
    let u = mem.cast<u8>(mem.addr(us));
    mem.cast<u16>(u)[0] = u16.wrap(name.len() * 2);
    mem.cast<u16>(u)[1] = u16.wrap(name.len() * 2 + 2);
    mem.cast<*u16>(mem.offset(u, 8))[0] = wname;
    var [6]int oa;
    let o = mem.cast<u8>(mem.addr(oa));
    mem.cast<u32>(o)[0] = 48;
    mem.cast<*u8>(mem.offset(o, 16))[0] = u;
    var [2]int iosb;
    var *u8 h = mem.null<u8>();
    // SYNCHRONIZE, FILE_SHARE_READ | FILE_SHARE_WRITE, FILE_OPEN
    let st = NtCreateFile(mem.addr(h), 1048576, o, mem.cast<u8>(mem.addr(iosb)), mem.null<u8>(), 0, 3, 1, 0, mem.null<u8>(), 0);
    if st < 0 { panic("scheduler: cannot open \\Device\\Afd (status {st})"); }
    ps[0].afd = h;
    CreateIoCompletionPort(h, ps[0].port, 0, 0);
    SetFileCompletionNotificationModes(h, 2); // FILE_SKIP_SET_EVENT_ON_HANDLE
}

fn baseHandle(int s, u32 code) : int unsafe {
    var int base = 0;
    var u32 got = 0;
    let r = WSAIoctl(u64.wrap(s), code, mem.null<u8>(), 0, mem.cast<u8>(mem.addr(base)), 8, mem.addr(got), mem.null<u8>(), mem.null<u8>());
    r == 0 ? base : 0
}

fn pollRegister(*PollDesc pd) : bool unsafe {
    var base = baseHandle(pd[0].fd, u32(SIO_BASE_HANDLE));
    if base == 0 { base = baseHandle(pd[0].fd, u32(SIO_BSP_HANDLE_POLL)); }
    if base == 0 { return false; }
    pd[0].os.base = base;
    pd[0].os.gen += 1;
    pd[0].os.pending = 0;
    pd[0].os.events = 0;
    true
}

fn pollDeregister(*PollDesc pd) unsafe {
    afdCancel(pd);
    // a completion still on its way is stale from here on
    pd[0].os.gen += 1;
    pd[0].os.pending = 0;
}

fn afdCancel(*PollDesc pd) unsafe {
    if pd[0].os.pending == 0 { return; }
    let op = mem.cast<AfdOp>(bitsPtr(pd[0].os.pending));
    var [2]int iosb;
    NtCancelIoFileEx(pollState()[0].afd, mem.cast<u8>(mem.addr(op[0].iosb)), mem.cast<u8>(mem.addr(iosb)));
}

fn afdWant(*PollDesc pd) : int unsafe {
    var want = 0;
    if !mem.isNull(pd[0].rq.head) { want = want | AFD_READ; }
    if !mem.isNull(pd[0].wq.head) { want = want | AFD_WRITE; }
    want
}

// afdSubmit asks AFD to complete when pd's socket has one of the events
// in want (pd's lock held).
fn afdSubmit(*PollDesc pd, int want) unsafe {
    let op = mem.cast<AfdOp>(calloc(1, mem.size<AfdOp>()));
    op[0].pd = pd;
    op[0].gen = pd[0].os.gen;
    op[0].iosb[0] = STATUS_PENDING;
    let info = mem.cast<u8>(mem.addr(op[0].info));
    mem.cast<int>(info)[0] = 9223372036854775807; // no timeout
    mem.cast<u32>(mem.offset(info, 8))[0] = 1;
    mem.cast<int>(mem.offset(info, 16))[0] = pd[0].os.base;
    mem.cast<u32>(mem.offset(info, 24))[0] = u32.wrap(want | AFD_POLL_LOCAL_CLOSE);
    let st = NtDeviceIoControlFile(pollState()[0].afd, mem.null<u8>(), mem.null<u8>(), mem.cast<u8>(op),
        mem.cast<u8>(mem.addr(op[0].iosb)), u32(IOCTL_AFD_POLL), info, 32, info, 32);
    if st != STATUS_PENDING && st < 0 {
        // AFD refused: let the waiters retry their operation, which fails
        free(mem.cast<u8>(op));
        pd[0].rready = 1;
        pd[0].wready = 1;
        waitqWakeAll(mem.addr(pd[0].rq), WAKE_OK);
        waitqWakeAll(mem.addr(pd[0].wq), WAKE_OK);
        return;
    }
    pd[0].os.pending = ptrBits(mem.cast<u8>(op));
    pd[0].os.events = want;
}

// pollArm makes sure a poll request covers what pd's waiters wait for
// (pd's lock held): AFD polls are one-shot and level-triggered.
fn pollArm(*PollDesc pd, bool write) unsafe {
    let want = afdWant(pd);
    if want == 0 { return; }
    if pd[0].os.pending != 0 {
        // the request in flight is cancelled and asked again with all of
        // it when its completion arrives
        if pd[0].os.events & want != want { afdCancel(pd); }
        return;
    }
    afdSubmit(pd, want);
}

fn pollNow(int fd, bool write) : bool { false }

fn pollWait(int timeoutNs) unsafe {
    let ps = pollState();
    var ms = 4294967295; // INFINITE
    if timeoutNs >= 0 { ms = (timeoutNs + 999999) / 1000000; }
    if ms > 4294967294 && timeoutNs >= 0 { ms = 4294967294; }
    var u32 n = 0;
    if GetQueuedCompletionStatusEx(ps[0].port, ps[0].entries, u32(RT_EVENTS), mem.addr(n), u32.wrap(ms), 0) == 0 { return; }
    var i = 0;
    while i < int(n) {
        // OVERLAPPED_ENTRY: key, overlapped, internal, bytes
        let ov = mem.cast<*u8>(mem.offset(ps[0].entries, i * 32 + 8))[0];
        if mem.isNull(ov) {
            core.atomicStore(mem.addr(ps[0].woken), 0);
        } else {
            afdDone(mem.cast<AfdOp>(ov));
        }
        i += 1;
    }
}

// afdDone handles a finished poll request: readiness for its socket's
// waiters, then a new request if some still wait.
fn afdDone(*AfdOp op) unsafe {
    let pd = op[0].pd;
    spinLock(mem.addr(pd[0].lock));
    let stale = op[0].gen != pd[0].os.gen;
    if !stale && pd[0].os.pending == ptrBits(mem.cast<u8>(op)) { pd[0].os.pending = 0; }
    spinUnlock(mem.addr(pd[0].lock));
    if stale {
        free(mem.cast<u8>(op));
        return;
    }
    let status = int(mem.cast<i32>(mem.cast<u8>(mem.addr(op[0].iosb)))[0]);
    var r = false;
    var w = false;
    if status == STATUS_CANCELLED {
        // asked again below with what the waiters want now
    } else if status < 0 {
        r = true;
        w = true;
    } else {
        let info = mem.cast<u8>(mem.addr(op[0].info));
        if mem.cast<u32>(mem.offset(info, 8))[0] > 0 {
            let ev = int(mem.cast<u32>(mem.offset(info, 24))[0]);
            if ev & AFD_POLL_LOCAL_CLOSE != 0 {
                r = true;
                w = true;
            }
            if ev & AFD_READ != 0 { r = true; }
            if ev & AFD_WRITE != 0 { w = true; }
        }
    }
    free(mem.cast<u8>(op));
    if r || w { pollNotify(pd, r, w); }
    spinLock(mem.addr(pd[0].lock));
    if pd[0].registered != 0 && pd[0].os.pending == 0 {
        let want = afdWant(pd);
        if want != 0 { afdSubmit(pd, want); }
    }
    spinUnlock(mem.addr(pd[0].lock));
}

fn pollWake() unsafe {
    let ps = pollState();
    if !core.atomicCas(mem.addr(ps[0].woken), 0, 1) { return; }
    PostQueuedCompletionStatus(ps[0].port, 0, 0, mem.null<u8>());
}
