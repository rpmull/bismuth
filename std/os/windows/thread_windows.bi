// OS threads and what belongs to one (kernel32, avrt): a thread of its own
// outside the task scheduler, carrying a context; MMCSS scheduling;
// power throttling (EcoQoS); and SRW locks, which work on any thread,
// including ones Windows calls back on.
//
// Some state belongs to the OS thread rather than to a task: a COM
// apartment, impersonation, the thread's desktop, its DPI awareness, an
// MMCSS registration. Bismuth tasks run on a pool of threads and may move
// at any await, so code that sets such state runs on a thread of its own:
//
//   fn capture(Chan<Frame> out) {
//       let d = windows.openInputDesktop().expect("input desktop");
//       d.setThread().expect("SetThreadDesktop");
//       let mm = windows.mmcss("Capture");
//       loop { out.send(grab()); }
//   }
//   let t = windows.thread(frames, capture)?;     // frames: a Chan<Frame>
//   ...
//   t.join();

@link("kernel32") extern c fn CreateThread(*u8 attrs, u64 stack, *u8 start, *u8 arg, u32 flags, *u32 id) : int;
@link("kernel32") extern c fn SetProcessInformation(int process, i32 cls, *u8 info, u32 size) : i32;
@link("kernel32") extern c fn SetThreadInformation(int thread, i32 cls, *u8 info, u32 size) : i32;
@link("kernel32") extern c fn AcquireSRWLockExclusive(*u8 lock);
@link("kernel32") extern c fn ReleaseSRWLockExclusive(*u8 lock);
@link("kernel32") extern c fn AcquireSRWLockShared(*u8 lock);
@link("kernel32") extern c fn ReleaseSRWLockShared(*u8 lock);
@link("kernel32") extern c fn TryAcquireSRWLockExclusive(*u8 lock) : u8;
@link("kernel32") extern c fn TryAcquireSRWLockShared(*u8 lock) : u8;
@link("avrt") extern c fn AvSetMmThreadCharacteristicsW(*u16 task, *u32 index) : int;
@link("avrt") extern c fn AvRevertMmThreadCharacteristics(int h) : i32;
@link("avrt") extern c fn AvSetMmThreadPriority(int h, i32 priority) : i32;

// ---------------------------------------------------------------- OS threads

// OsThread is a thread started with thread(). join() waits for it and
// closes it; close() lets it run on alone.
struct OsThread {
    priv int h;
    priv int id;
}

struct ThreadBox<T> {
    T ctx;
    fn(T) body;
}

struct ThreadStart {
    fn(*u8) run;
    *u8 box;
}

// thread runs body(ctx) on a new OS thread of its own (CreateThread, an
// 8 MB stack), outside the task scheduler: its blocking calls block only
// it, and what it sets on its thread stays there. body is a function or a
// lambda that captures nothing; what it needs comes in ctx (copies of
// Chan, Atomic and Mutex share one object, so results go back that way).
fn thread<T>(T ctx, fn(T) body) : OsThread ! WinError unsafe {
    core.markThreaded();
    let b = mem.alloc<ThreadBox<T>>(1);
    mem.write(b, 0, ThreadBox<T> { ctx: ctx, body: body });
    let s = mem.alloc<ThreadStart>(1);
    mem.write(s, 0, ThreadStart { run: (*u8 p) => runThreadBox<T>(p), box: mem.cast<u8>(b) });
    var u32 id = 0;
    // STACK_SIZE_PARAM_IS_A_RESERVATION
    let h = CreateThread(mem.null<u8>(), 8388608, core.fnAddr(bicWinThread), mem.cast<u8>(s), 65536, mem.addr(id));
    if h == 0 {
        let e = lastError("CreateThread");
        mem.drop(b, 0);
        mem.free(b);
        mem.drop(s, 0);
        mem.free(s);
        return e;
    }
    OsThread { h: h, id: int(id) }
}

fn runThreadBox<T>(*u8 p) unsafe {
    let b = mem.cast<ThreadBox<T>>(p);
    let f = b[0].body;
    f(b[0].ctx);
    mem.drop(b, 0);
    mem.free(b);
}

export c fn bicWinThread(*u8 p) : u32 unsafe {
    let s = mem.cast<ThreadStart>(p);
    let run = s[0].run;
    let box = s[0].box;
    mem.drop(s, 0);
    mem.free(s);
    run(box);
    0
}

impl OsThread {
    fn id(view self) : int { self.id }

    fn handle(view self) : int { self.h }

    // join waits up to timeoutMs (-1: no limit) for the thread to end and
    // then closes its handle; false on a timeout (the handle stays open).
    fn join(view self, int timeoutMs = -1) : bool unsafe {
        let ms = timeoutMs < 0 ? u32.wrap(INFINITE_WAIT) : u32.wrap(timeoutMs);
        if int(WaitForSingleObject(self.h, ms)) != WAIT_OBJECT_0 { return false; }
        closeHandle(self.h);
        true
    }

    // isRunning reports whether the thread has not ended.
    fn isRunning(view self) : bool unsafe { int(WaitForSingleObject(self.h, 0)) == WAIT_TIMEOUT }

    // close lets go of the thread's handle; it runs on.
    fn close(view self) unsafe { closeHandle(self.h); }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("OsThread({self.id})"); }
}

// currentThreadId is the calling OS thread's id.
fn currentThreadId() : int unsafe { int(GetCurrentThreadId()) }

// ---------------------------------------------------------------- MMCSS

// MmcssPriority is AVRT_PRIORITY.
enum MmcssPriority { VeryLow, Low, Normal, High, Critical }

// Mmcss is the calling thread's registration with the Multimedia Class
// Scheduler Service. revert() ends it, on the same thread.
struct Mmcss {
    priv int h;
    priv int index;
}

// mmcss registers the calling OS thread for an MMCSS task ("Games", "Pro
// Audio", "Capture", "Playback", "Audio", "Distribution", ... from
// HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks):
// it is scheduled ahead of ordinary threads.
fn mmcss(view str task) : Mmcss ! WinError unsafe {
    let w = wide(task);
    var u32 index = 0;
    let h = AvSetMmThreadCharacteristicsW(w.asSlice().data(), mem.addr(index));
    if h == 0 { return lastError("AvSetMmThreadCharacteristicsW {task}"); }
    Mmcss { h: h, index: int(index) }
}

impl Mmcss {
    // index is the task index MMCSS gave (to register more threads of the
    // same task, as Rust's callers pass it back).
    fn index(view self) : int { self.index }

    fn setPriority(view self, MmcssPriority p) : void ! WinError unsafe {
        let v = match p {
            VeryLow => -2,
            Low => -1,
            Normal => 0,
            High => 1,
            Critical => 2,
        };
        if AvSetMmThreadPriority(self.h, i32(v)) == 0 { return lastError("AvSetMmThreadPriority"); }
    }

    fn revert(view self) unsafe { AvRevertMmThreadCharacteristics(self.h); }
}

// ---------------------------------------------------------------- power throttling

// PowerThrottling is a process's or thread's EcoQoS: Auto lets Windows
// decide, On runs it on efficient cores at low clocks, Off keeps it at
// full speed even when its windows are hidden.
enum PowerThrottling { Auto, On, Off }

// setProcessPowerThrottling sets this process's execution-speed
// throttling (SetProcessInformation, ProcessPowerThrottling); with
// ignoreTimerResolution, its timer resolution requests are also ignored
// while throttled (Windows 11).
fn setProcessPowerThrottling(PowerThrottling t, bool ignoreTimerResolution = false) : void ! WinError unsafe {
    // PROCESS_POWER_THROTTLING_STATE: Version, ControlMask, StateMask
    var [3]u32 s;
    s[0] = 1;
    let speed = 1;
    let timer = ignoreTimerResolution ? 4 : 0;
    s[1] = t == .Auto ? 0 : u32(speed | timer);
    s[2] = t == .On ? u32(speed | timer) : 0;
    // ProcessPowerThrottling
    if SetProcessInformation(GetCurrentProcess(), 4, mem.cast<u8>(mem.addr(s)), 12) == 0 { return lastError("SetProcessInformation ProcessPowerThrottling"); }
}

// setThreadPowerThrottling sets the calling OS thread's
// (SetThreadInformation, ThreadPowerThrottling).
fn setThreadPowerThrottling(PowerThrottling t) : void ! WinError unsafe {
    // THREAD_POWER_THROTTLING_STATE: Version, ControlMask, StateMask
    var [3]u32 s;
    s[0] = 1;
    s[1] = t == .Auto ? 0 : 1;
    s[2] = t == .On ? 1 : 0;
    if SetThreadInformation(GetCurrentThread(), 3, mem.cast<u8>(mem.addr(s)), 12) == 0 { return lastError("SetThreadInformation ThreadPowerThrottling"); }
}

// ---------------------------------------------------------------- SRW locks

// SrwLock is a slim reader/writer lock: exclusive or shared, not
// reentrant, on any OS thread (it blocks the thread, not a task, so hold
// it briefly and never across an await). Copies share one lock; it is
// freed with the last.
struct SrwLock {
    priv *SrwCell c;

    fn new() : SrwLock unsafe {
        let c = mem.allocZeroed<SrwCell>(1);
        c[0].refs = 1;
        SrwLock { c: c }
    }

    fn lock(view self) unsafe { AcquireSRWLockExclusive(mem.cast<u8>(mem.addr(self.c[0].lock))); }

    fn unlock(view self) unsafe { ReleaseSRWLockExclusive(mem.cast<u8>(mem.addr(self.c[0].lock))); }

    fn lockShared(view self) unsafe { AcquireSRWLockShared(mem.cast<u8>(mem.addr(self.c[0].lock))); }

    fn unlockShared(view self) unsafe { ReleaseSRWLockShared(mem.cast<u8>(mem.addr(self.c[0].lock))); }

    fn tryLock(view self) : bool unsafe { TryAcquireSRWLockExclusive(mem.cast<u8>(mem.addr(self.c[0].lock))) != 0 }

    fn tryLockShared(view self) : bool unsafe { TryAcquireSRWLockShared(mem.cast<u8>(mem.addr(self.c[0].lock))) != 0 }

    // with runs f holding the lock exclusively.
    fn with(view self, fn() f) {
        self.lock();
        f();
        self.unlock();
    }

    fn clone(view self) : SrwLock unsafe {
        core.atomicAdd(mem.addr(self.c[0].refs), 1);
        SrwLock { c: self.c }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.c[0].refs), -1) == 1 { mem.free(self.c); }
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("SrwLock"); }
}

// SrwCell is the SRWLOCK (one pointer, zero when unlocked) and the count
// of SrwLock copies.
struct SrwCell {
    int lock;
    int refs;
}
