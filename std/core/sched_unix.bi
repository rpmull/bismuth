// Scheduler pieces shared by Linux and macOS: switching between fibers
// and the readiness check. A fiber is entered the first time on a stack
// of its own (reserved with mmap, with a guard page below it) by
// fiberStart: makecontext and setcontext on Linux and Intel Macs
// (sched_linux.bi, sched_darwin_amd64.bi), and on Apple Silicon, where
// Apple does not support them, a stack switch the linker provides
// (sched_darwin_arm64.bi). From then on it is switched to and from with
// _setjmp and _longjmp, which save only the callee-saved registers and
// make no system call. The poller (epoll, kqueue) is in sched_linux.bi
// and sched_darwin.bi.

extern c fn _setjmp(*u8 jb) : i32;
extern c fn _longjmp(*u8 jb, i32 v);
extern c fn mmap(*u8 addr, int len, i32 prot, i32 flags, i32 fd, int off) : *u8;
extern c fn madvise(*u8 addr, int len, i32 advice) : i32;
extern c fn mprotect(*u8 addr, int len, i32 prot) : i32;
extern c fn mincore(*u8 addr, int len, *u8 vec) : i32;
@cname("poll") extern c fn rtPoll(*u8 fds, u64 n, i32 timeout) : i32;
@cname("close") extern c fn rtClose(i32 fd) : i32;

const RT_JMPBUF = 512;   // bigger than any jmp_buf (glibc arm64: 312)
const RT_UCONTEXT = 8192; // bigger than any ucontext_t (glibc arm64: 4560)
const RT_GUARD = 16384;  // one guard page, of the largest page size used
const RT_TRAPBUF = 528;  // a panicTrap's jmp_buf: RT_JMPBUF, 16-byte aligned in it

// trapCapture and trapResume are panicTrap's register save and its jump
// back: _setjmp and _longjmp, as fibers switch (bic keeps every slot of a
// function that calls setjmp apart, as returning twice needs)
@cname("_setjmp") extern c fn trapCapture(*u8 jb) : i32;

fn trapResume(*u8 ctx) unsafe { _longjmp(ctx, 1); }

// PollOs is what the Unix pollers keep per descriptor: nothing.
struct PollOs {
    int unused;
}

fn ctxWorkerInit(*Worker w) unsafe {
    w[0].ctx = calloc(1, RT_JMPBUF);
    w[0].uc = calloc(1, RT_UCONTEXT);
}

fn ctxThreadInit(*Worker w) {}

// ctxThreadExit undoes ctxThreadInit before a retired worker's thread ends.
fn ctxThreadExit(*Worker w) {}

fn ctxFiberInit(*Fiber f) unsafe { f[0].ctx = calloc(1, RT_JMPBUF); }

// ctxFiberCool gives an idle fiber's stack pages back to the OS, keeping
// the address range; the fiber starts afresh when next used.
fn ctxFiberCool(*Fiber f) unsafe {
    if !mem.isNull(f[0].stack) { madvise(f[0].stack, RT_STACK, i32(MADV_GIVE_BACK)); }
    if f[0].started != 0 {
        core.atomicAdd(mem.addr(sched()[0].nwarm), -1);
        stackCooled(f);
    }
    f[0].started = 0;
    f[0].sp = mem.null<u8>();
}

// ctxFiberTrim gives back the pages of f's stack below where it switched
// out, less RT_TRIM_MARGIN, and measures the stack: mincore says which of
// its pages are resident, so the deepest one is how deep it has gone since
// its last trim, and what stays is what it holds. Called with f's trimming
// set while f is parked or pooled (fibersTrim, which says why it is safe).
fn ctxFiberTrim(*Fiber f) unsafe {
    if f[0].started == 0 || mem.isNull(f[0].stack) || mem.isNull(f[0].sp) { return; }
    let pg = stackPage();
    let base = f[0].stack;
    let n = RT_STACK / pg;
    // one byte a page: 256 for 4 KiB pages, 64 for 16 KiB
    var [256]u8 vec;
    if n > 256 || mincore(base, RT_STACK, mem.cast<u8>(mem.addr(vec))) != 0 { return; }
    let lowest = core.bitcast<int>(base);
    let cut = ((core.bitcast<int>(f[0].sp) - RT_TRIM_MARGIN) & (0 - pg)) - lowest;
    // the guard page is never resident; an unguarded stack's bottom page
    // is, once ctxCheck has read it (the shared zero page), so neither
    // says how deep the stack went
    let skip = f[0].guarded != 0 ? RT_GUARD / pg : 1;
    var deepest = -1;
    var resident = 0;
    var below = 0;
    var i = 0;
    while i < n {
        if (vec[i] & 1) != 0 {
            if deepest < 0 && i >= skip { deepest = i; }
            resident += 1;
            if i * pg < cut { below += 1; }
        }
        i += 1;
    }
    // above the guard page (if any); the bottom of an unguarded stack reads
    // as zero again, as its overflow check expects (ctxCheck)
    let from = f[0].guarded != 0 ? RT_GUARD : 0;
    if below > 0 && cut > from { madvise(mem.offset(base, from), cut - from, i32(MADV_GIVE_BACK)); }
    let depth = deepest < 0 ? 0 : RT_STACK - deepest * pg;
    fiberMeasured(f, (resident - below) * pg, depth, below * pg);
}

// stackPage is the system's page size, which madvise and mincore work in.
fn stackPage() : int unsafe {
    let p = core.static<int>("rt.stackPage");
    if p[0] == 0 { p[0] = heapOsPageSize(); }
    p[0]
}

// ctxSwap saves the caller's registers in save and resumes to. It is kept
// out of line and holds nothing across _setjmp, so resuming through
// _longjmp finds nothing it needs changed.
@noinline
fn ctxSwap(*u8 save, *u8 to) unsafe {
    if _setjmp(save) == 0 { _longjmp(to, 1); }
}

// ctxStart saves the worker's registers in save and enters a new fiber at
// fiberMain on its own stack (uc is the worker's ucontext buffer).
@noinline
fn ctxStart(*u8 save, *u8 uc, *u8 stack) unsafe {
    if _setjmp(save) == 0 {
        fiberStart(uc, stack);
        panic("scheduler: a fiber could not start");
    }
}

// Stacks are cut from slabs of RT_SLAB, mapped together (so starting
// many tasks at once does not queue every worker on the kernel's lock for
// the address space) and never unmapped: idle ones are reused, and their
// pages given back (ctxFiberCool). Guard pages cost two memory mappings
// per stack, and Linux allows about 65,000 mappings a process, so the
// first RT_GUARDED stacks get one and later ones go without: those are
// checked for overflow each time their task switches out, by reading the
// bottom RT_CANARY_BYTES of the stack, which only an overflow writes. The
// check only reads and expects zeros, so a stack's bottom page is never
// touched: reading it maps the kernel's shared zero page, where writing a
// canary word cost every unguarded task a page of its own (about half of
// an idle task's memory).
const RT_SLAB = 64;
const RT_GUARDED = 16384;
const RT_CANARY_BYTES = 256;

struct StackSlabs {
    int lock;
    *u8 next;
    int left;
    int guarded;
    int mapped;       // atomic: bytes of slabs mapped (ctxStacksReserved)
}

// RT_STACK_WARM is what rtStackBytesCommitted counts for a stack started
// and not measured yet: a guess (a task parked on a socket in a server
// touches about this much); fibersTrim measures it with mincore.
const RT_STACK_WARM = 16384;

// ctxStacksReserved is the address space of the stack slabs: mapped once
// and kept, the pages of idle ones given back (ctxFiberCool).
fn ctxStacksReserved() : int unsafe { core.atomicLoad(mem.addr(stackSlabs()[0].mapped)) }

fn stackSlabs() : *StackSlabs unsafe { core.static<StackSlabs>("rt.stacks") }

fn stackAlloc(*Fiber f) unsafe {
    let st = stackSlabs();
    spinLock(mem.addr(st[0].lock));
    if st[0].left == 0 {
        // PROT_READ | PROT_WRITE
        let p = mmap(mem.null<u8>(), RT_STACK * RT_SLAB, 3, MAP_STACK_FLAGS, -1, 0);
        if p == bitsPtr(-1) {
            spinUnlock(mem.addr(st[0].lock));
            panic("scheduler: out of memory for a task's stack");
        }
        st[0].next = p;
        st[0].left = RT_SLAB;
        core.atomicAdd(mem.addr(st[0].mapped), RT_STACK * RT_SLAB);
    }
    let p = st[0].next;
    st[0].next = mem.offset(p, RT_STACK);
    st[0].left -= 1;
    var guard = st[0].guarded < RT_GUARDED;
    if guard { st[0].guarded += 1; }
    spinUnlock(mem.addr(st[0].lock));
    f[0].guarded = 0;
    if guard && mprotect(p, RT_GUARD, 0) == 0 { f[0].guarded = 1; }
    f[0].stack = p;
}

fn ctxSwitchIn(*Worker w, *Fiber f) unsafe {
    if f[0].started != 0 {
        ctxSwap(w[0].ctx, f[0].ctx);
        return;
    }
    if mem.isNull(f[0].stack) { stackAlloc(f); }
    f[0].started = 1;
    core.atomicAdd(mem.addr(sched()[0].nwarm), 1);
    stackWarmed(f, RT_STACK_WARM);
    ctxStart(w[0].ctx, w[0].uc, f[0].stack);
}

// ctxCheck panics if f overflowed an unguarded stack.
// The stack's bottom stays zero (a fresh mapping, or pages given back by
// ctxFiberCool) until a frame reaches it; frames hold return addresses
// and saved registers, so an overflow leaves some of these words nonzero.
fn ctxCheck(*Fiber f) unsafe {
    if f[0].guarded != 0 || mem.isNull(f[0].stack) { return; }
    let w = mem.cast<int>(f[0].stack);
    var any = 0;
    var i = 0;
    while i < RT_CANARY_BYTES / 8 {
        any = any | w[i] | w[i + 1] | w[i + 2] | w[i + 3];
        i += 4;
    }
    if any != 0 { panic("task stack overflow (a task's stack is {RT_STACK / 1024} KiB)"); }
}

fn ctxSwitchOut(*Worker w, *Fiber f) unsafe { ctxSwapOut(f, w[0].ctx); }

// ctxSwapOut is ctxSwap for a fiber switching out to its worker, noting
// in f.sp the address of its own frame first: the fiber resumes here, in
// this frame, so nothing it will use lies more than this frame's size
// below sp (fibersTrim keeps RT_TRIM_MARGIN).
@noinline
fn ctxSwapOut(*Fiber f, *u8 to) unsafe {
    var int here = 0;
    f[0].sp = mem.cast<u8>(mem.addr(here));
    if _setjmp(f[0].ctx) == 0 { _longjmp(to, 1); }
}

// pollNow reports whether fd is readable (write false) or writable now.
fn pollNow(int fd, bool write) : bool unsafe {
    // struct pollfd: i32 fd, i16 events, i16 revents; POLLIN 1, POLLOUT 4
    var int pfd = 0;
    let p = mem.cast<u8>(mem.addr(pfd));
    mem.cast<i32>(p)[0] = i32.wrap(fd);
    mem.cast<i16>(mem.offset(p, 4))[0] = write ? i16(4) : i16(1);
    pollNowRaw(p)
}

// pollArm is for Windows, where each wait asks the poller once.
fn pollArm(*PollDesc pd, bool write) {}
