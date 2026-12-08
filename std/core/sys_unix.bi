// Runtime pieces shared by Linux and macOS: raw I/O, pthreads, clocks and
// float formatting through libc. The numbers that differ between the two
// (clock ids, sysconf names, errno's accessor) are in sys_linux.bi and
// sys_darwin.bi.

extern c fn write(i32 fd, *u8 buf, int n) : int;
extern c fn read(i32 fd, *u8 buf, int n) : int;
extern c fn isatty(i32 fd) : i32;
extern c fn snprintf(*u8 buf, int n, *u8 fmt, ...) : i32;

extern c fn pthread_create(*u8 tid, *u8 attr, *u8 start, *u8 arg) : i32;
extern c fn pthread_detach(u64 tid) : i32;
extern c fn pthread_attr_init(*u8 attr) : i32;
extern c fn pthread_attr_setstacksize(*u8 attr, int size) : i32;
extern c fn pthread_attr_destroy(*u8 attr) : i32;
extern c fn pthread_mutex_init(*u8 m, *u8 attr) : i32;
extern c fn pthread_mutex_lock(*u8 m) : i32;
extern c fn pthread_mutex_unlock(*u8 m) : i32;
extern c fn pthread_cond_init(*u8 c, *u8 attr) : i32;
extern c fn pthread_cond_wait(*u8 c, *u8 m) : i32;
extern c fn pthread_cond_timedwait(*u8 c, *u8 m, *u8 abstime) : i32;
extern c fn pthread_cond_broadcast(*u8 c) : i32;
extern c fn pthread_key_create(*u8 key, *u8 dtor) : i32;
extern c fn pthread_setspecific(u64 key, *u8 v) : i32;
extern c fn pthread_getspecific(u64 key) : *u8;
extern c fn pthread_cond_signal(*u8 cv) : i32;
extern c fn sysconf(i32 name) : int;
extern c fn clock_gettime(i32 clk, *u8 ts) : i32;
extern c fn nanosleep(*u8 req, *u8 rem) : i32;
extern c fn sched_yield() : i32;

// fmtFloatC formats one float with a printf conversion taking a precision
// (%.*f, %.*e, %.*g) into buf and returns the length.
fn fmtFloatC(*u8 buf, int n, *u8 fmt, i32 prec, f64 val) : i32 unsafe { snprintf(buf, n, fmt, prec, val) }

// ---------------------------------------------------------------- sync

fn syncNew() : Sync unsafe {
    let mu = calloc(1, 64);
    let cv = calloc(1, 64);
    pthread_mutex_init(mu, mem.null<u8>());
    pthread_cond_init(cv, mem.null<u8>());
    Sync { mu: mu, cv: cv }
}

fn syncLock(view Sync s) unsafe { pthread_mutex_lock(s.mu); }
fn syncUnlock(view Sync s) unsafe { pthread_mutex_unlock(s.mu); }
fn syncWait(view Sync s) unsafe { pthread_cond_wait(s.cv, s.mu); }
fn syncNotify(view Sync s) unsafe { pthread_cond_broadcast(s.cv); }
fn syncNotifyOne(view Sync s) unsafe { pthread_cond_signal(s.cv); }

// waits at most ns nanoseconds (wall clock deadline)
fn syncWaitFor(view Sync s, int ns) unsafe {
    var [2]int ts;
    clock_gettime(CLOCK_REALTIME, mem.cast<u8>(mem.addr(ts)));
    var nsec = ts[1] + ns;
    ts[0] += nsec / 1000000000;
    ts[1] = nsec % 1000000000;
    pthread_cond_timedwait(s.cv, s.mu, mem.cast<u8>(mem.addr(ts)));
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

fn sleepRaw(int ns) unsafe {
    var [2]int ts;
    ts[0] = ns / 1000000000;
    ts[1] = ns % 1000000000;
    nanosleep(mem.cast<u8>(mem.addr(ts)), mem.null<u8>());
}

// cpuCount is how many CPUs this process may run on: the online ones,
// fewer when its affinity mask allows fewer (taskset, cpusets: Linux;
// cpuAffinityCount), so a pinned program starts as many workers as it
// has cores.
fn cpuCount() : int {
    let n = sysconf(SC_NPROCESSORS_ONLN);
    let a = cpuAffinityCount();
    if a > 0 && (n <= 0 || a < n) { return a; }
    n > 0 ? n : 1
}

fn sysYield() unsafe { sched_yield(); }

// ---------------------------------------------------------------- threads

// threadStart runs poolWorker (which 0), a scheduler worker (2), the
// scheduler's monitor (3) or a startThread function (4) on a new detached
// thread with the default stack (THREAD_STACK_DEFAULT: 8 MB on macOS, the
// system's default elsewhere).
fn threadStart(int which, *u8 arg) unsafe { threadStartStack(which, arg, 0); }

// threadSpawnFn starts a startThread function (threadFnMain) on a thread
// with a stack of stack bytes (0: the default).
fn threadSpawnFn(*u8 arg, int stack) unsafe { threadStartStack(4, arg, stack); }

// threadStartStack is threadStart with a stack of stack bytes (0: the
// default).
fn threadStartStack(int which, *u8 arg, int stack) unsafe {
    markThreaded();
    var u64 tid = 0;
    var start = core.fnAddr(poolWorker);
    if which == 2 { start = core.fnAddr(workerMain); }
    if which == 3 { start = core.fnAddr(monitorMain); }
    if which == 4 { start = core.fnAddr(threadFnMain); }
    var attr = mem.null<u8>();
    let size = stack > 0 ? stack : THREAD_STACK_DEFAULT;
    if size > 0 {
        // pthread_attr_t: 56 bytes on Linux, 64 on macOS
        attr = calloc(1, 128);
        pthread_attr_init(attr);
        // rounded up to whole pages, as some libcs require
        pthread_attr_setstacksize(attr, (size + 65535) / 65536 * 65536);
    }
    pthread_create(mem.cast<u8>(mem.addr(tid)), attr, start, arg);
    if !mem.isNull(attr) {
        pthread_attr_destroy(attr);
        free(attr);
    }
    pthread_detach(tid);
}

// The task-local slot: [0] the pthread key, [1] set once it exists.
fn tlsCell() : *int unsafe { mem.cast<int>(core.static<[2]int>("rt.taskkey")) }

fn tlsInit() unsafe {
    pthread_key_create(mem.cast<u8>(tlsCell()), mem.null<u8>());
    // key 0 is valid; remember that init ran
    tlsCell()[1] = 1;
}

fn tlsReady() : bool unsafe { tlsCell()[1] != 0 }
fn tlsGet() : *u8 unsafe { pthread_getspecific(u64.wrap(tlsCell()[0])) }
fn tlsSet(*u8 v) unsafe { pthread_setspecific(u64.wrap(tlsCell()[0]), v); }

// panicTrap's thread-local key (trapThreadKey makes it once)
fn trapKeyNew() : int unsafe {
    var k = 0;
    pthread_key_create(mem.cast<u8>(mem.addr(k)), mem.null<u8>());
    k
}

fn trapKeyGet(int key) : *u8 unsafe { pthread_getspecific(u64.wrap(key)) }
fn trapKeySet(int key, *u8 v) unsafe { pthread_setspecific(u64.wrap(key), v); }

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

// The heap's thread-local slot: a pthread key whose destructor gets the
// heap when its thread ends.
fn heapTlsNew(*u8 dtor) : int unsafe {
    var k = 0;
    pthread_key_create(mem.cast<u8>(mem.addr(k)), dtor);
    k
}

fn heapTlsGet(int key) : *u8 unsafe { pthread_getspecific(u64.wrap(key)) }
fn heapTlsSet(int key, *u8 v) unsafe { pthread_setspecific(u64.wrap(key), v); }
