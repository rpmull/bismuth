// Runtime pieces for the web (wasm32): the C library calls go to the
// runtime's Linux emulation (runtime.js), and there is one thread, so
// locks do nothing and every wait runs the scheduler's tasks meanwhile
// (webRound, sched_web.bi), as a single-threaded event loop does.

extern c fn write(i32 fd, *u8 buf, int n) : int;
extern c fn read(i32 fd, *u8 buf, int n) : int;
extern c fn isatty(i32 fd) : i32;
extern c fn snprintf(*u8 buf, int n, *u8 fmt, ...) : i32;

extern c fn sysconf(i32 name) : int;
extern c fn clock_gettime(i32 clk, *u8 ts) : i32;
extern c fn nanosleep(*u8 req, *u8 rem) : i32;

// fmtFloatC formats one float with a printf conversion taking a precision
// (%.*f, %.*e, %.*g) into buf and returns the length.
fn fmtFloatC(*u8 buf, int n, *u8 fmt, i32 prec, f64 val) : i32 unsafe { snprintf(buf, n, fmt, prec, val) }

// ---------------------------------------------------------------- sync

fn syncNew() : Sync unsafe {
    Sync { mu: calloc(1, 8), cv: calloc(1, 8) }
}

fn syncLock(view Sync s) {}
fn syncUnlock(view Sync s) {}

// a wait may end early (as a condition variable's may): the caller looks
// again at what it waits for
fn syncWait(view Sync s) unsafe { webRound(-1); }
fn syncNotify(view Sync s) unsafe { pollWake(); }
fn syncNotifyOne(view Sync s) unsafe { pollWake(); }
fn syncWaitFor(view Sync s, int ns) unsafe { webRound(ns < 0 ? 0 : ns); }

fn syncFree(view Sync s) unsafe {
    free(s.mu);
    free(s.cv);
}

// ---------------------------------------------------------------- time

fn nowNanos() : int unsafe {
    var [2]int ts;
    clock_gettime(CLOCK_MONOTONIC, mem.cast<u8>(mem.addr(ts)));
    ts[0] * 1000000000 + ts[1]
}

// unixNanos is wall-clock time in nanoseconds since 1970.
fn unixNanos() : int unsafe {
    var [2]int ts;
    clock_gettime(CLOCK_REALTIME, mem.cast<u8>(mem.addr(ts)));
    ts[0] * 1000000000 + ts[1]
}

// sleepRaw sleeps ns nanoseconds; on the program's thread, the tasks run
// meanwhile.
fn sleepRaw(int ns) unsafe {
    let end = nowNanos() + ns;
    loop {
        let left = end - nowNanos();
        if left <= 0 { return; }
        if inTask() {
            pollWait(left);
        } else {
            webRound(left);
        }
    }
}

// cpuCount: the page has one thread.
fn cpuCount() : int { 1 }

fn sysYield() {}

// ---------------------------------------------------------------- threads

// threadStart: the page has one thread. The scheduler's first worker is
// that thread (webRound runs it); its monitor is not needed, and the
// parallel-for pool has no other workers (cpuCount is 1).
fn threadStart(int which, *u8 arg) unsafe { threadStartStack(which, arg, 0); }

fn threadStartStack(int which, *u8 arg, int stack) unsafe {
    if which == 2 {
        let w = mem.cast<Worker>(arg);
        if w[0].id == 0 { tlsSet(arg); }
        return;
    }
    if which == 4 { webFatal("startThread: the web has one thread (spawn a task instead)"); }
}

// thread-local slots: plain cells, there being one thread
fn tlsCell() : *int unsafe { mem.cast<int>(core.static<[2]int>("rt.taskkey")) }
fn tlsInit() unsafe { tlsCell()[1] = 1; }
fn tlsReady() : bool unsafe { tlsCell()[1] != 0 }
fn tlsGet() : *u8 unsafe { bitsPtr(tlsCell()[0]) }
fn tlsSet(*u8 v) unsafe { tlsCell()[0] = ptrBits(v); }

const WEB_KEYS = 64;

// webFatal ends the program with msg. Not panic: these run under every
// allocation and spawn, and a panic there would make each task's
// analysis see the panic machinery's hooks (taskPanicCatch).
fn webFatal(str msg) unsafe {
    let line = "fatal: {msg}\n";
    write(2, line.cstr(), line.len());
    abort();
}

fn webKeys() : *int unsafe { mem.cast<int>(core.static<[65]int>("rt.webkeys")) }

fn webKeyNew() : int unsafe {
    let k = webKeys();
    k[0] += 1;
    if k[0] >= WEB_KEYS { webFatal("too many thread-local keys"); }
    k[0]
}

fn trapKeyNew() : int unsafe { webKeyNew() }
fn trapKeyGet(int key) : *u8 unsafe { bitsPtr(webKeys()[key]) }
fn trapKeySet(int key, *u8 v) unsafe { webKeys()[key] = ptrBits(v); }

// ---------------------------------------------------------------- BismuthAllocator

@cname("mmap") extern c fn heapMmap(*u8 addr, int len, i32 prot, i32 flags, i32 fd, int off) : *u8;
@cname("munmap") extern c fn heapMunmap(*u8 addr, int len) : i32;
@cname("madvise") extern c fn heapMadvise(*u8 addr, int len, i32 advice) : i32;

// heapOsMap maps n bytes of zeroed memory aligned to align (a power of
// two), or returns null. It maps n + align bytes and unmaps what lies
// outside the aligned part.
fn heapOsMap(int n, int align) : *u8 unsafe {
    let extra = align > 4096 ? align : 0;
    let p = heapMmap(mem.null<u8>(), n + extra, 3, MAP_PRIVATE_ANON, -1, 0);
    let a = core.bitcast<int>(p);
    if a == -1 || a == 0 { return mem.null<u8>(); }
    if extra == 0 { return p; }
    let b = (a + align - 1) & (0 - align);
    if b > a { heapMunmap(p, b - a); }
    let tail = a + n + extra - (b + n);
    if tail > 0 { heapMunmap(core.bitcast<*u8>(b + n), tail); }
    core.bitcast<*u8>(b)
}

fn heapOsUnmap(*u8 p, int n) unsafe { heapMunmap(p, n); }

// heapOsNoHuge keeps transparent huge pages out of n bytes at p (Linux):
// with THP "always", a 2 MiB-aligned half of a segment that a few small
// blocks touch became one resident huge page, and a 4 KiB discard could
// not give part of it back, which cost release bic 12% more peak memory
// than glibc's malloc on x86-64 (issue 687).
fn heapOsNoHuge(*u8 p, int n) unsafe {
    if MADV_NOHUGEPAGE != 0 { heapMadvise(p, n, i32(MADV_NOHUGEPAGE)); }
}

// heapOsDiscard gives the pages of n bytes at p back to the system but
// keeps them mapped: they read as zero (Linux), or as before or zero (macOS)
// when next touched.
fn heapOsDiscard(*u8 p, int n) unsafe { heapMadvise(p, n, i32(MADV_GIVE_BACK)); }

// heapOsDecommit gives the pages of n bytes at p back to the system, as
// heapOsDiscard does; heapOsCommit, before they are used again, counts
// them in the footprint again on macOS and has nothing to do on Linux.
fn heapOsDecommit(*u8 p, int n) unsafe { heapMadvise(p, n, i32(MADV_GIVE_BACK)); }
fn heapOsCommit(*u8 p, int n) : bool unsafe {
    if MADV_TAKE_BACK != 0 { heapMadvise(p, n, i32(MADV_TAKE_BACK)); }
    true
}

// heapOsPageSize is the size of the system's pages, what heapOsDecommit
// gives back one of at least (4 KiB; 16 KiB on Apple silicon).
fn heapOsPageSize() : int unsafe { sysconf(SC_PAGESIZE) }

// The heap's thread-local slot (the one thread never ends, so no
// destructor runs).
fn heapTlsNew(*u8 dtor) : int unsafe { webKeyNew() }
fn heapTlsGet(int key) : *u8 unsafe { bitsPtr(webKeys()[key]) }
fn heapTlsSet(int key, *u8 v) unsafe { webKeys()[key] = ptrBits(v); }

// The runtime's Linux numbers.

const CLOCK_REALTIME = 0;
const CLOCK_MONOTONIC = 1;
const SC_NPROCESSORS_ONLN = 84;
const SC_PAGESIZE = 30;
// the stack of a thread std starts with no size asked: 0, the system's
// default (the stack ulimit, 8 MB on most systems)
const THREAD_STACK_DEFAULT = 0;

@cname("__errno_location") extern c fn errnoPtr() : *i32;

fn sysInit() {}

// rawLock guards stdout: one thread needs no lock.
fn rawLock(*u8 m) {}
fn rawUnlock(*u8 m) {}

// BismuthAllocator maps memory with these flags
const MAP_PRIVATE_ANON = 34;    // MAP_PRIVATE | MAP_ANONYMOUS
// the allocator's segments ask for no transparent huge pages (issue 687)
const MADV_NOHUGEPAGE = 15;
// pages given back: MADV_DONTNEED; nothing to do to take them again
const MADV_GIVE_BACK = 4;
const MADV_TAKE_BACK = 0;
