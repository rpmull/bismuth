// Runtime pieces for the web (wasm32): the C library calls go to the
// runtime's Linux emulation (runtime.js). Until the program starts a
// thread (startThread: a Worker on the same, shared, memory; #796) there
// is one, so locks do nothing and every wait runs the scheduler's tasks
// meanwhile (webRound, sched_web.bi), as a single-threaded event loop
// does. Once there are threads, locks and waits are futexes
// (memory.atomic.wait64 and notify), except on the program's first
// thread, the page's, which the browser does not let block: it spins for
// a lock and runs its tasks while it waits.

extern c fn write(i32 fd, *u8 buf, int n) : int;
extern c fn read(i32 fd, *u8 buf, int n) : int;
extern c fn isatty(i32 fd) : i32;
extern c fn snprintf(*u8 buf, int n, *u8 fmt, ...) : i32;

extern c fn sysconf(i32 name) : int;
extern c fn clock_gettime(i32 clk, *u8 ts) : i32;
extern c fn nanosleep(*u8 req, *u8 rem) : i32;

// lowered by the backend (mwasm/wfunc.bi): memory.atomic.wait64 (0 woken,
// 1 not equal, 2 timed out; a negative timeout waits for good) and
// notify, and the global holding this thread's thread-local block (null
// on the first thread)
extern c fn __bi_wait64(*int p, int expected, int timeoutNs) : i32;
extern c fn __bi_notify(*int p, i32 count) : i32;
extern c fn __bi_tls_base() : *u8;
// runtime.js: a Worker running entry(arg) on the stack [stack, stack + size)
// with the thread-local block tls
extern c fn __bi_thread_spawn(*u8 entry, *u8 arg, *u8 stack, int size, *u8 tls) : i32;

// fmtFloatC formats one float with a printf conversion taking a precision
// (%.*f, %.*e, %.*g) into buf and returns the length.
fn fmtFloatC(*u8 buf, int n, *u8 fmt, i32 prec, f64 val) : i32 unsafe { snprintf(buf, n, fmt, prec, val) }

// ---------------------------------------------------------------- sync

fn syncNew() : Sync unsafe {
    Sync { mu: calloc(1, 8), cv: calloc(1, 8) }
}

fn webThreaded() : bool unsafe { core.atomicLoad(core.static<int>("rt.threaded")) != 0 }

// onFirstThread: the page's thread (or node's main one), which runs the
// tasks and may not block
fn onFirstThread() : bool unsafe { mem.isNull(__bi_tls_base()) }

// futexLock takes the lock word w: 0 free, 1 held, 2 held with waiters.
fn futexLock(*int w) unsafe {
    if core.atomicCas(w, 0, 1) { return; }
    loop {
        if core.atomicXchg(w, 2) == 0 { return; }
        if !onFirstThread() { __bi_wait64(w, 2, -1); }
    }
}

fn futexUnlock(*int w) unsafe {
    if core.atomicXchg(w, 0) == 2 { __bi_notify(w, i32(1)); }
}

// WEB_POLL_NS: how long the first thread waits for another thread's
// notify before it looks again (it can't block on the futex)
const WEB_POLL_NS = 1000000;

fn syncLock(view Sync s) unsafe {
    if webThreaded() { futexLock(mem.cast<int>(s.mu)); }
}

fn syncUnlock(view Sync s) unsafe {
    if webThreaded() { futexUnlock(mem.cast<int>(s.mu)); }
}

// a wait may end early (as a condition variable's may): the caller looks
// again at what it waits for
fn syncWait(view Sync s) unsafe {
    if !webThreaded() {
        webRound(-1);
        return;
    }
    syncWaitThreaded(s, -1);
}

fn syncWaitFor(view Sync s, int ns) unsafe {
    if !webThreaded() {
        webRound(ns < 0 ? 0 : ns);
        return;
    }
    syncWaitThreaded(s, ns < 0 ? 0 : ns);
}

// syncWaitThreaded waits up to ns (negative: until notified) with s held.
fn syncWaitThreaded(view Sync s, int ns) unsafe {
    let cv = mem.cast<int>(s.cv);
    let seq = core.atomicLoad(cv);
    futexUnlock(mem.cast<int>(s.mu));
    if onFirstThread() {
        webRound(ns < 0 || ns > WEB_POLL_NS ? WEB_POLL_NS : ns);
    } else {
        __bi_wait64(cv, seq, ns);
    }
    futexLock(mem.cast<int>(s.mu));
}

fn syncNotify(view Sync s) unsafe {
    if webThreaded() {
        let cv = mem.cast<int>(s.cv);
        core.atomicAdd(cv, 1);
        __bi_notify(cv, i32(2147483647));
    }
    pollWake();
}

fn syncNotifyOne(view Sync s) unsafe {
    if webThreaded() {
        let cv = mem.cast<int>(s.cv);
        core.atomicAdd(cv, 1);
        __bi_notify(cv, i32(1));
    }
    pollWake();
}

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
    var int cell = 0;
    loop {
        let left = end - nowNanos();
        if left <= 0 { return; }
        if !onFirstThread() {
            // another thread blocks
            __bi_wait64(mem.addr(cell), 0, left);
        } else if inTask() {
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

// threadStart: the scheduler's one worker is the page's thread (webRound
// runs it); its monitor is not needed, and the parallel-for pool has no
// other workers (cpuCount is 1).
fn threadStart(int which, *u8 arg) unsafe { threadStartStack(which, arg, 0); }

fn threadStartStack(int which, *u8 arg, int stack) unsafe {
    if which == 2 {
        let w = mem.cast<Worker>(arg);
        if w[0].id == 0 { tlsSet(arg); }
        return;
    }
}

// threadSpawnFn is startThread's: only a program that starts a thread has
// one (and so a shared memory, which the backend gives a module that
// imports __bi_thread_spawn)
fn threadSpawnFn(*u8 arg, int stack) unsafe { threadSpawn(arg, stack); }

// THREAD_STACK_WEB: a started thread's data stack when none is asked for
const THREAD_STACK_WEB = 4194304;

// threadSpawn runs threadFnMain(arg) on a Worker sharing the program's
// memory (startThread), with a data stack of stack bytes and a
// thread-local block of its own, which the runtime frees when it ends.
fn threadSpawn(*u8 arg, int stack) unsafe {
    markThreaded();
    let size = stack > 0 ? (stack + 15) / 16 * 16 : THREAD_STACK_WEB;
    let lo = calloc(1, size);
    let tls = calloc(1, WEB_TLS_BYTES);
    if mem.isNull(lo) || mem.isNull(tls) { webFatal("startThread: out of memory for the thread's stack"); }
    if __bi_thread_spawn(core.fnAddr(threadFnMain), arg, lo, size, tls) != i32(0) {
        webFatal("startThread: this page can't start threads (it needs SharedArrayBuffer: serve it cross-origin isolated, with Cross-Origin-Opener-Policy: same-origin and Cross-Origin-Embedder-Policy: require-corp)");
    }
}

// A thread's thread-local block: [0] the task slot, [1] set once it
// exists, [2 + k] key k's value (WEB_KEYS of them). The first thread's is
// static; another's the runtime gives it (__bi_tls_base).
const WEB_TLS_BYTES = 8 * (2 + 65);

fn tlsBlock() : *int unsafe {
    let b = __bi_tls_base();
    if mem.isNull(b) { return mem.cast<int>(core.static<[67]int>("rt.tls0")); }
    mem.cast<int>(b)
}

fn tlsCell() : *int unsafe { tlsBlock() }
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

// webKeys: key k's value is webKeys()[k] (k from 1), this thread's; the
// count of keys is the program's
fn webKeys() : *int unsafe { mem.offset(tlsBlock(), 2) }

fn webKeyNew() : int unsafe {
    let k = core.atomicAdd(core.static<int>("rt.webkeys"), 1) + 1;
    if k >= WEB_KEYS { webFatal("too many thread-local keys"); }
    k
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

// rawLock guards stdout once there are threads.
fn rawLock(*u8 m) unsafe { futexLock(mem.cast<int>(m)); }
fn rawUnlock(*u8 m) unsafe { futexUnlock(mem.cast<int>(m)); }

// BismuthAllocator maps memory with these flags
const MAP_PRIVATE_ANON = 34;    // MAP_PRIVATE | MAP_ANONYMOUS
// the allocator's segments ask for no transparent huge pages (issue 687)
const MADV_NOHUGEPAGE = 15;
// pages given back: MADV_DONTNEED; nothing to do to take them again
const MADV_GIVE_BACK = 4;
const MADV_TAKE_BACK = 0;

// how much print collects before it writes (a terminal's is written at
// each print), the most worker threads, and a worker's run queue in fibers
const OUT_CAP = 65536;
const RT_MAXW = 512;
const RT_RQ = 256;
// whether tables made at run time are too large for the memory there is
const RT_SMALL = false;
fn ryuFixed() : *u64 unsafe { mem.null<u64>() }

extern c fn strtod(*u8 s, *u8 end) : f64;
extern c fn strtoll(*u8 s, *u8 end, i32 base) : i64;
