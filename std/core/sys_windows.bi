// Windows runtime pieces: raw I/O through the Universal C Runtime
// (ucrtbase.dll), threads, SRW locks, condition variables, clocks and
// thread-local storage through kernel32.dll.

@cname("_write") extern c fn crtWrite(i32 fd, *u8 buf, u32 n) : i32;
@cname("_read") extern c fn crtRead(i32 fd, *u8 buf, u32 n) : i32;
@cname("_isatty") extern c fn isatty(i32 fd) : i32;
@cname("_errno") extern c fn errnoPtr() : *i32;
@cname("_setmode") extern c fn crtSetmode(i32 fd, i32 mode) : i32;
@cname("_set_abort_behavior") extern c fn crtSetAbortBehavior(u32 flags, u32 mask) : u32;
@cname("_configure_narrow_argv") extern c fn crtConfigureArgv(i32 mode) : i32;
@cname("_initialize_narrow_environment") extern c fn crtInitEnvironment() : i32;
@cname("__p___argc") extern c fn crtArgc() : *i32;
@cname("__p___argv") extern c fn crtArgv() : *int;
@cname("__stdio_common_vsprintf") extern c fn crtVsprintf(u64 options, *u8 buf, u64 n, *u8 fmt, *u8 locale, *u8 args) : i32;

@link("kernel32") extern c fn SetErrorMode(u32 mode) : u32;
@link("kernel32") extern c fn SetConsoleOutputCP(u32 cp) : i32;
@link("kernel32") extern c fn CreateThread(*u8 attrs, u64 stack, *u8 start, *u8 arg, u32 flags, *u32 tid) : *u8;
@link("kernel32") extern c fn CloseHandle(*u8 h) : i32;
@link("kernel32") extern c fn AcquireSRWLockExclusive(*u8 lock);
@link("kernel32") extern c fn ReleaseSRWLockExclusive(*u8 lock);
@link("kernel32") extern c fn SleepConditionVariableSRW(*u8 cv, *u8 lock, u32 ms, u32 flags) : i32;
@link("kernel32") extern c fn WakeAllConditionVariable(*u8 cv);
@link("kernel32") extern c fn WakeConditionVariable(*u8 cv);
@link("kernel32") extern c fn QueryPerformanceCounter(*int count) : i32;
@link("kernel32") extern c fn QueryPerformanceFrequency(*int freq) : i32;
@link("kernel32") extern c fn GetSystemTimePreciseAsFileTime(*int ft);
@link("kernel32") extern c fn CreateWaitableTimerExW(*u8 attrs, *u8 name, u32 flags, u32 access) : *u8;
@link("kernel32") extern c fn SetWaitableTimer(*u8 timer, *int due, i32 period, *u8 done, *u8 arg, i32 resume) : i32;
@link("kernel32") extern c fn WaitForSingleObject(*u8 h, u32 ms) : u32;
@link("kernel32") extern c fn Sleep(u32 ms);
@link("kernel32") extern c fn SwitchToThread() : i32;
@link("kernel32") extern c fn GetActiveProcessorCount(u16 group) : u32;
@link("kernel32") extern c fn TlsAlloc() : u32;
@link("kernel32") extern c fn TlsGetValue(u32 index) : *u8;
@link("kernel32") extern c fn TlsSetValue(u32 index, *u8 value) : i32;

const INFINITE = 4294967295;
const O_BINARY = 32768;

// sysInit runs before main: the command line (ucrt keeps it once asked),
// byte-exact stdio as on Linux and macOS (no \n to \r\n), UTF-8 console
// output, and no error dialog boxes for crashes or aborts.
fn sysInit() unsafe {
    SetErrorMode(32771);            // SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX
    crtSetAbortBehavior(0, 3);      // no abort message box, no Windows Error Reporting
    crtConfigureArgv(1);            // _crt_argv_unexpanded_arguments
    crtInitEnvironment();
    let st = rtState();
    st[0] = int(crtArgc()[0]);
    st[1] = crtArgv()[0];
    crtSetmode(0, O_BINARY);
    crtSetmode(1, O_BINARY);
    crtSetmode(2, O_BINARY);
    SetConsoleOutputCP(65001);
}

fn write(i32 fd, *u8 buf, int n) : int unsafe {
    int(crtWrite(fd, buf, u32.wrap(n < 1073741824 ? n : 1073741824)))
}

fn read(i32 fd, *u8 buf, int n) : int unsafe {
    int(crtRead(fd, buf, u32.wrap(n < 1073741824 ? n : 1073741824)))
}

// fmtFloatC formats one float with a printf conversion taking a precision
// (%.*f, %.*e, %.*g). ucrt has no exported snprintf: its printf family is
// __stdio_common_vsprintf, whose va_list on x64 is just the arguments in
// consecutive 8-byte slots.
fn fmtFloatC(*u8 buf, int n, *u8 fmt, i32 prec, f64 val) : i32 unsafe {
    var [2]u64 args;
    args[0] = u64.wrap(int(prec));
    args[1] = core.bitcast<u64>(val);
    // _CRT_INTERNAL_PRINTF_STANDARD_SNPRINTF_BEHAVIOR: C99 snprintf results
    crtVsprintf(2, buf, u64.wrap(n), fmt, mem.null<u8>(), mem.cast<u8>(mem.addr(args)))
}

// rawLock guards stdout: a zeroed SRW lock is a ready one.
fn rawLock(*u8 m) unsafe { AcquireSRWLockExclusive(m); }
fn rawUnlock(*u8 m) unsafe { ReleaseSRWLockExclusive(m); }

// ---------------------------------------------------------------- sync

// Sync's mu is an SRWLOCK and cv a CONDITION_VARIABLE: zeroed is initialized.
fn syncNew() : Sync unsafe { Sync { mu: calloc(1, 64), cv: calloc(1, 64) } }

fn syncLock(view Sync s) unsafe { AcquireSRWLockExclusive(s.mu); }
fn syncUnlock(view Sync s) unsafe { ReleaseSRWLockExclusive(s.mu); }
fn syncWait(view Sync s) unsafe { SleepConditionVariableSRW(s.cv, s.mu, u32.wrap(INFINITE), 0); }
fn syncNotify(view Sync s) unsafe { WakeAllConditionVariable(s.cv); }
fn syncNotifyOne(view Sync s) unsafe { WakeConditionVariable(s.cv); }

// waits at most ns nanoseconds
fn syncWaitFor(view Sync s, int ns) unsafe {
    var ms = (ns + 999999) / 1000000;
    if ms < 0 { ms = 0; }
    if ms > 4294967294 { ms = 4294967294; }
    SleepConditionVariableSRW(s.cv, s.mu, u32.wrap(ms), 0);
}

fn syncFree(view Sync s) unsafe {
    free(s.mu);
    free(s.cv);
}

// ---------------------------------------------------------------- time

fn nowNanos() : int unsafe {
    var int count = 0;
    var int freq = 0;
    QueryPerformanceCounter(mem.addr(count));
    QueryPerformanceFrequency(mem.addr(freq));
    if freq <= 0 { return 0; }
    // split so count * 1e9 cannot overflow
    (count / freq) * 1000000000 + (count % freq) * 1000000000 / freq
}

// unixNanos is wall-clock time in nanoseconds since 1970 (FILETIME counts
// 100 ns ticks since 1601).
fn unixNanos() : int unsafe {
    var int ft = 0;
    GetSystemTimePreciseAsFileTime(mem.addr(ft));
    (ft - 116444736000000000) * 100
}

// sleepRaw sleeps on a high-resolution waitable timer (Windows 10 1803+),
// or Sleep's milliseconds without one.
fn sleepRaw(int ns) unsafe {
    // CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS
    let t = CreateWaitableTimerExW(mem.null<u8>(), mem.null<u8>(), 2, 2031619);
    if mem.isNull(t) {
        Sleep(u32.wrap(ns / 1000000));
        return;
    }
    var int due = -(ns / 100); // negative: relative, in 100 ns ticks
    if due == 0 { due = -1; }
    SetWaitableTimer(t, mem.addr(due), 0, mem.null<u8>(), mem.null<u8>(), 0);
    WaitForSingleObject(t, u32.wrap(INFINITE));
    CloseHandle(t);
}

fn cpuCount() : int unsafe {
    let n = int(GetActiveProcessorCount(65535)); // ALL_PROCESSOR_GROUPS
    n > 0 ? n : 1
}

fn sysYield() unsafe { SwitchToThread(); }

// ---------------------------------------------------------------- threads

// Thread entry points that Windows calls with its own calling convention.
export c fn bicPoolThread(*u8 arg) : u32 unsafe {
    poolWorker(arg);
    0
}

export c fn bicWorkerThread(*u8 arg) : u32 unsafe {
    workerMain(arg);
    0
}

export c fn bicMonitorThread(*u8 arg) : u32 unsafe {
    monitorMain(arg);
    0
}

export c fn bicFnThread(*u8 arg) : u32 unsafe {
    threadFnMain(arg);
    0
}

// threadStart runs poolWorker (which 0), a scheduler worker (2), the
// scheduler's monitor (3) or a startThread function (4) on a new thread
// with an 8 MB stack, as Linux and macOS give their main thread.
fn threadStart(int which, *u8 arg) unsafe { threadStartStack(which, arg, 0); }

// threadSpawnFn starts a startThread function (threadFnMain) on a thread
// with a stack of stack bytes (0: the default).
fn threadSpawnFn(*u8 arg, int stack) unsafe { threadStartStack(4, arg, stack); }

// threadStartStack is threadStart with a stack of stack bytes reserved
// (0: 8 MB).
fn threadStartStack(int which, *u8 arg, int stack) unsafe {
    markThreaded();
    var start = core.fnAddr(bicPoolThread);
    if which == 2 { start = core.fnAddr(bicWorkerThread); }
    if which == 3 { start = core.fnAddr(bicMonitorThread); }
    if which == 4 { start = core.fnAddr(bicFnThread); }
    // STACK_SIZE_PARAM_IS_A_RESERVATION
    let h = CreateThread(mem.null<u8>(), u64(stack > 0 ? stack : 8388608), start, arg, 65536, mem.null<u32>());
    if !mem.isNull(h) { CloseHandle(h); }
}

// The task-local slot: [0] the TLS index, [1] set once it exists.
fn tlsCell() : *int unsafe { mem.cast<int>(core.static<[2]int>("rt.taskkey")) }

fn tlsInit() unsafe {
    tlsCell()[0] = int(TlsAlloc());
    tlsCell()[1] = 1;
}

fn tlsReady() : bool unsafe { tlsCell()[1] != 0 }
fn tlsGet() : *u8 unsafe { TlsGetValue(u32.wrap(tlsCell()[0])) }
fn tlsSet(*u8 v) unsafe { TlsSetValue(u32.wrap(tlsCell()[0]), v); }

// panicTrap's thread-local slot (trapThreadKey makes it once). As the
// heap's, a read keeps the thread's last error.
fn trapKeyNew() : int unsafe { int(TlsAlloc()) }

fn trapKeyGet(int key) : *u8 unsafe {
    let e = heapGetLastError();
    let p = TlsGetValue(u32.wrap(key));
    heapSetLastError(e);
    p
}

fn trapKeySet(int key, *u8 v) unsafe {
    let e = heapGetLastError();
    TlsSetValue(u32.wrap(key), v);
    heapSetLastError(e);
}

// ---------------------------------------------------------------- BismuthAllocator

@link("kernel32") @cname("VirtualAlloc") extern c fn heapVirtualAlloc(*u8 addr, u64 size, u32 kind, u32 protect) : *u8;
@link("kernel32") @cname("VirtualFree") extern c fn heapVirtualFree(*u8 addr, u64 size, u32 kind) : i32;
@link("kernel32") @cname("GetLastError") extern c fn heapGetLastError() : u32;
@link("kernel32") @cname("SetLastError") extern c fn heapSetLastError(u32 code);

const HEAP_MEM_COMMIT = 12288;      // MEM_COMMIT | MEM_RESERVE
const HEAP_MEM_RESERVE = 8192;      // MEM_RESERVE
const HEAP_MEM_RELEASE = 32768;     // MEM_RELEASE
const HEAP_MEM_RESET = 524288;      // MEM_RESET
const HEAP_MEM_COMMIT_ONLY = 4096;  // MEM_COMMIT, in a range already reserved
const HEAP_MEM_DECOMMIT = 16384;    // MEM_DECOMMIT

// heapOsMap maps n bytes of zeroed memory aligned to align (a power of
// two), or returns null. VirtualAlloc aligns to 64 KiB; for more, it
// reserves n + align bytes to find an aligned address, releases them and
// maps there, trying again if another thread took the address meanwhile.
fn heapOsMap(int n, int align) : *u8 unsafe {
    if align <= 65536 { return heapVirtualAlloc(mem.null<u8>(), u64.wrap(n), u32(HEAP_MEM_COMMIT), 4); }
    var tries = 0;
    while tries < 16 {
        let p = heapVirtualAlloc(mem.null<u8>(), u64.wrap(n + align), u32(HEAP_MEM_RESERVE), 1);
        if mem.isNull(p) { return p; }
        heapVirtualFree(p, 0, u32(HEAP_MEM_RELEASE));
        let b = (core.bitcast<int>(p) + align - 1) & (0 - align);
        let q = heapVirtualAlloc(core.bitcast<*u8>(b), u64.wrap(n), u32(HEAP_MEM_COMMIT), 4);
        if !mem.isNull(q) { return q; }
        tries += 1;
    }
    mem.null<u8>()
}

fn heapOsUnmap(*u8 p, int n) unsafe { heapVirtualFree(p, 0, u32(HEAP_MEM_RELEASE)); }

// heapOsNoHuge: Windows maps large pages only when asked (MEM_LARGE_PAGES).
fn heapOsNoHuge(*u8 p, int n) {}

// heapOsDiscard tells the system the pages of n bytes at p hold nothing
// to keep (MEM_RESET): they stay committed and usable, but are not paged
// out or counted in the working set until written again.
fn heapOsDiscard(*u8 p, int n) unsafe { heapVirtualAlloc(p, u64.wrap(n), u32(HEAP_MEM_RESET), 4); }

// heapOsDecommit gives the pages of n bytes at p back to the system,
// commit charge and all (MEM_DECOMMIT), so private bytes go down as well
// as the working set; heapOsCommit commits them again before they are
// used (false when the system has no memory for them).
fn heapOsDecommit(*u8 p, int n) unsafe { heapVirtualFree(p, u64.wrap(n), u32(HEAP_MEM_DECOMMIT)); }
fn heapOsCommit(*u8 p, int n) : bool unsafe { !mem.isNull(heapVirtualAlloc(p, u64.wrap(n), u32(HEAP_MEM_COMMIT_ONLY), 4)) }

// heapOsPageSize is the size of the system's pages, which MEM_DECOMMIT and
// MEM_COMMIT work in: 4 KiB on x86-64 and arm64 Windows.
fn heapOsPageSize() : int { 4096 }

// The heap's thread-local slot: thread-local storage, so a thread has one
// heap whichever fiber runs on it, as a pthread key gives Linux and macOS
// (#435). Fiber-local storage gave every task's fiber a heap of its own,
// a 4 MiB segment or more that a parked task kept. TlsGetValue clears the
// thread's last error when it succeeds, and every allocation and free asks
// it: the code a failed call left must still be there for GetLastError
// after them.
//
// TLS has no destructor, so dtor is not kept: bicTlsCallback, which bic
// lists in the executable's TLS directory when the program has it, hands
// a thread's heap to bicHeapThreadExit when the thread ends. heapTlsCell
// holds [0] the index + 1 (0 until heapTlsNew made it) and [1] the
// callback's address, taken here so that a program with the allocator
// has the callback and one without it has no TLS directory.
fn heapTlsCell() : *int unsafe { mem.cast<int>(core.static<[2]int>("rt.heaptls")) }

fn heapTlsNew(*u8 dtor) : int unsafe {
    let k = int(TlsAlloc());
    let c = heapTlsCell();
    c[1] = core.bitcast<int>(core.fnAddr(bicTlsCallback));
    core.atomicStore(c, k + 1);
    k
}

fn heapTlsGet(int key) : *u8 unsafe {
    let e = heapGetLastError();
    let p = TlsGetValue(u32.wrap(key));
    heapSetLastError(e);
    p
}

fn heapTlsSet(int key, *u8 v) unsafe { TlsSetValue(u32.wrap(key), v); }

// bicTlsCallback is the program's PE TLS callback, which the loader calls
// on every thread of the process as it starts and ends, whoever made it:
// the scheduler's workers (a retired one too), the parallel-for pool's,
// startThread's, the monitor, and threads a C library or Windows starts
// that call back into Bismuth code. On DLL_THREAD_DETACH (3) it gives the
// ending thread's heap to the pool. It runs under the loader lock, which
// bicHeapThreadExit never waits for. A process that exits gets
// DLL_PROCESS_DETACH (0) instead, after the other threads were killed:
// its heaps are left as they are, nothing will use them again.
export c fn bicTlsCallback(*u8 module, u32 reason, *u8 reserved) unsafe {
    if reason != 3 { return; }
    let k = core.atomicLoad(heapTlsCell());
    if k == 0 { return; }
    let p = TlsGetValue(u32.wrap(k - 1));
    if mem.isNull(p) { return; }
    TlsSetValue(u32.wrap(k - 1), mem.null<u8>());
    bicHeapThreadExit(p);
}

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
