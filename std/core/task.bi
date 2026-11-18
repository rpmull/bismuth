// Concurrency runtime: the job pool behind `parallel for`, tasks behind
// `spawn`/`await`, and the shared-state types Atomic, Mutex and Chan.
// Everything here is ordinary Bismuth over pthreads.

extern c fn pthread_create(*u8 tid, *u8 attr, *u8 start, *u8 arg) : i32;
extern c fn pthread_detach(u64 tid) : i32;
extern c fn pthread_mutex_init(*u8 m, *u8 attr) : i32;
extern c fn pthread_cond_init(*u8 c, *u8 attr) : i32;
extern c fn pthread_cond_wait(*u8 c, *u8 m) : i32;
extern c fn pthread_cond_timedwait(*u8 c, *u8 m, *u8 abstime) : i32;
extern c fn pthread_cond_broadcast(*u8 c) : i32;
extern c fn pthread_key_create(*u8 key, *u8 dtor) : i32;
extern c fn pthread_setspecific(u32 key, *u8 v) : i32;
extern c fn pthread_getspecific(u32 key) : *u8;
extern c fn sysconf(i32 name) : int;
extern c fn clock_gettime(i32 clk, *u8 ts) : i32;
extern c fn nanosleep(*u8 req, *u8 rem) : i32;
extern c fn sched_yield() : i32;

// ---------------------------------------------------------------- sync

// Sync is a mutex + condition variable pair on the heap.
struct Sync {
    *u8 mu;
    *u8 cv;
}

fn syncNew() : Sync -> unsafe {
    let mu = calloc(1, 64);
    let cv = calloc(1, 64);
    pthread_mutex_init(mu, mem.null<u8>());
    pthread_cond_init(cv, mem.null<u8>());
    Sync { mu: mu, cv: cv }
}

fn syncLock(view Sync s) -> unsafe { pthread_mutex_lock(s.mu); };
fn syncUnlock(view Sync s) -> unsafe { pthread_mutex_unlock(s.mu); };
fn syncWait(view Sync s) -> unsafe { pthread_cond_wait(s.cv, s.mu); };
fn syncNotify(view Sync s) -> unsafe { pthread_cond_broadcast(s.cv); };

// waits at most ns nanoseconds (wall clock deadline)
fn syncWaitFor(view Sync s, int ns) -> unsafe {
    var [2]int ts;
    clock_gettime(0, mem.cast<u8>(mem.addr(ts)));
    var nsec = ts[1] + ns;
    ts[0] += nsec / 1000000000;
    ts[1] = nsec % 1000000000;
    pthread_cond_timedwait(s.cv, s.mu, mem.cast<u8>(mem.addr(ts)));
}

fn syncFree(view Sync s) -> unsafe {
    free(s.mu);
    free(s.cv);
}

// ---------------------------------------------------------------- time

fn nowNanos() : int -> unsafe {
    var [2]int ts;
    clock_gettime(1, mem.cast<u8>(mem.addr(ts)));
    ts[0] * 1000000000 + ts[1]
}

fn sleepRaw(int ns) -> unsafe {
    var [2]int ts;
    ts[0] = ns / 1000000000;
    ts[1] = ns % 1000000000;
    nanosleep(mem.cast<u8>(mem.addr(ts)), mem.null<u8>());
}

// sleep pauses the current task. Returns false if the task was cancelled.
fn sleep(Duration d) : bool -> {
    let end = nowNanos() + d.nanos;
    loop {
        if taskCancelled() { return false; }
        let left = end - nowNanos();
        if left <= 0 { return true; }
        sleepRaw(left < 10000000 ? left : 10000000);
    }
}

fn cpuCount() : int -> {
    let n = sysconf(84); // _SC_NPROCESSORS_ONLN
    n > 0 ? n : 1
}

// ---------------------------------------------------------------- job pool

struct Pool {
    Sync sync;
    int workers;
    int gen;
    bool started;
    int busy;
    // current job
    fn(int, int, int) job;
    int n;
    int chunk;
    int njobs;
    int next;
    int done;
    int active;
}

fn pool() : *Pool -> unsafe { core.static<Pool>("rt.pool") };

fn poolStart(*Pool p) -> unsafe {
    p[0].sync = syncNew();
    p[0].workers = cpuCount();
    if p[0].workers > 64 { p[0].workers = 64; }
    var i = 1;
    while i < p[0].workers {
        var u64 tid = 0;
        pthread_create(mem.cast<u8>(mem.addr(tid)), mem.null<u8>(), core.fnAddr(poolWorker), mem.cast<u8>(p));
        pthread_detach(tid);
        i += 1;
    }
    p[0].started = true;
}

fn poolWorker(*u8 arg) : *u8 -> unsafe {
    let p = mem.cast<Pool>(arg);
    var seen = 0;
    loop {
        syncLock(p[0].sync);
        while p[0].gen == seen {
            syncWait(p[0].sync);
        }
        seen = p[0].gen;
        core.atomicAdd(mem.addr(p[0].active), 1);
        syncUnlock(p[0].sync);
        poolRun(p);
        core.atomicAdd(mem.addr(p[0].active), -1);
    }
}

fn poolRun(*Pool p) -> unsafe {
    loop {
        let j = core.atomicAdd(mem.addr(p[0].next), 1);
        if j >= p[0].njobs { return; }
        let lo = j * p[0].chunk;
        var hi = lo + p[0].chunk;
        if hi > p[0].n { hi = p[0].n; }
        p[0].job(lo, hi, j);
        if core.atomicAdd(mem.addr(p[0].done), 1) + 1 == p[0].njobs {
            syncLock(p[0].sync);
            syncNotify(p[0].sync);
            syncUnlock(p[0].sync);
        }
    }
}

// chunkSize picks the default work split: about 4 jobs per core.
fn chunkSize(int n, int chunk) : int -> {
    if chunk > 0 { return chunk; }
    let w = unsafe { pool()[0].started ? pool()[0].workers : cpuCount() };
    var c = (n + w * 4 - 1) / (w * 4);
    c < 1 ? 1 : c
}

// parJobs is the number of jobs parallelFor will run for (n, chunk).
fn parJobs(int n, int chunk) : int -> {
    if n <= 0 { return 0; }
    let c = chunkSize(n, chunk);
    (n + c - 1) / c
}

// parallelFor runs job(lo, hi, jobIndex) over [0, n) on the shared pool.
fn parallelFor(int n, int chunk, fn(int, int, int) job) -> unsafe {
    if n <= 0 { return; }
    let c = chunkSize(n, chunk);
    let njobs = (n + c - 1) / c;
    let p = pool();
    // run inline when there is one job, or when already inside a parallel for
    if njobs == 1 || !core.atomicCas(mem.addr(p[0].busy), 0, 1) {
        var j = 0;
        while j < njobs {
            let lo = j * c;
            var hi = lo + c;
            if hi > n { hi = n; }
            job(lo, hi, j);
            j += 1;
        }
        return;
    }
    if !p[0].started { poolStart(p); }
    syncLock(p[0].sync);
    p[0].job = job;
    p[0].n = n;
    p[0].chunk = c;
    p[0].njobs = njobs;
    core.atomicStore(mem.addr(p[0].next), 0);
    core.atomicStore(mem.addr(p[0].done), 0);
    p[0].gen += 1;
    syncNotify(p[0].sync);
    syncUnlock(p[0].sync);
    poolRun(p);
    syncLock(p[0].sync);
    while core.atomicLoad(mem.addr(p[0].done)) < njobs {
        syncWait(p[0].sync);
    }
    syncUnlock(p[0].sync);
    // let workers leave poolRun before the next job is published
    while core.atomicLoad(mem.addr(p[0].active)) > 0 { sched_yield(); }
    core.atomicStore(mem.addr(p[0].busy), 0);
}

fn tileSizes(int w, int h, int tw, int th) : (int, int) -> {
    if tw > 0 && th > 0 { return (tw, th); }
    // default: full-width row bands, ~4 per core
    (w, chunkSize(h, 0))
}

fn parJobs2(int w, int h, int tw, int th) : int -> {
    if w <= 0 || h <= 0 { return 0; }
    let (a, b) = tileSizes(w, h, tw, th);
    ((w + a - 1) / a) * ((h + b - 1) / b)
}

// parallelFor2 runs job(x0, x1, y0, y1, jobIndex) over tiles of [0,w)x[0,h).
fn parallelFor2(int w, int h, int tw, int th, fn(int, int, int, int, int) job) -> {
    if w <= 0 || h <= 0 { return; }
    let (a, b) = tileSizes(w, h, tw, th);
    let cols = (w + a - 1) / a;
    let rows = (h + b - 1) / b;
    parallelFor(cols * rows, 1, (int lo, int hi, int j) => {
        var t = lo;
        while t < hi {
            let cx = t % cols;
            let cy = t / cols;
            let x0 = cx * a;
            let y0 = cy * b;
            let x1 = x0 + a > w ? w : x0 + a;
            let y1 = y0 + b > h ? h : y0 + b;
            job(x0, x1, y0, y1, t);
            t += 1;
        }
    });
}

// ---------------------------------------------------------------- tasks

struct TaskBlock {
    int handles;     // Task<T> values referring to this block
    int refs;        // handles + the running thread
    int state;       // 0 running, 1 finished
    int cancelled;
    Sync sync;
    fn(*u8) run;
    fn(*u8) dropResult;
    *u8 result;
    int resultSize;
}

fn taskKey() : *u32 -> unsafe { mem.cast<u32>(core.static<[2]int>("rt.taskkey")) };

fn taskInit() -> unsafe {
    pthread_key_create(mem.cast<u8>(taskKey()), mem.null<u8>());
    // key 0 is valid; remember that init ran
    mem.cast<u32>(taskKey())[1] = 1;
}

fn currentTask() : *TaskBlock -> unsafe {
    if taskKey()[1] == 0 { return mem.null<TaskBlock>(); }
    mem.cast<TaskBlock>(pthread_getspecific(taskKey()[0]))
}

// taskCancelled reports whether the current task has been asked to stop.
fn taskCancelled() : bool -> unsafe {
    let t = currentTask();
    !mem.isNull(t) && core.atomicLoad(mem.addr(t[0].cancelled)) != 0
}

fn taskSpawn(fn(*u8) run, int resultSize, fn(*u8) dropResult) : *u8 -> unsafe {
    if taskKey()[1] == 0 { taskInit(); }
    let t = mem.alloc<TaskBlock>(1);
    mem.write(t, 0, TaskBlock {
        handles: 1, refs: 2, state: 0, cancelled: 0, sync: syncNew(),
        run: run, dropResult: dropResult,
        result: malloc(resultSize > 0 ? resultSize : 1), resultSize: resultSize,
    });
    var u64 tid = 0;
    pthread_create(mem.cast<u8>(mem.addr(tid)), mem.null<u8>(), core.fnAddr(taskMain), mem.cast<u8>(t));
    pthread_detach(tid);
    mem.cast<u8>(t)
}

fn taskMain(*u8 arg) : *u8 -> unsafe {
    let t = mem.cast<TaskBlock>(arg);
    pthread_setspecific(taskKey()[0], arg);
    t[0].run(t[0].result);
    syncLock(t[0].sync);
    t[0].state = 1;
    syncNotify(t[0].sync);
    syncUnlock(t[0].sync);
    taskUnref(t);
    mem.null<u8>()
}

fn taskUnref(*TaskBlock t) -> unsafe {
    if core.atomicAdd(mem.addr(t[0].refs), -1) == 1 {
        if t[0].state == 1 && t[0].resultSize > 0 { t[0].dropResult(t[0].result); }
        free(t[0].result);
        syncFree(t[0].sync);
        free(mem.cast<u8>(t));
    }
}

fn taskJoin(*u8 h) -> unsafe {
    let t = mem.cast<TaskBlock>(h);
    syncLock(t[0].sync);
    while t[0].state == 0 { syncWait(t[0].sync); }
    syncUnlock(t[0].sync);
}

fn taskResult(*u8 h) : *u8 -> unsafe { mem.cast<TaskBlock>(h)[0].result };

fn taskDone(*u8 h) : bool -> unsafe { core.atomicLoad(mem.addr(mem.cast<TaskBlock>(h)[0].state)) == 1 };

// Task<T> is a running (or finished) background computation started with
// `spawn`. `await task` waits for it and yields its result. When the last
// Task value for an un-awaited task goes out of scope, the task is
// cancelled and waited for, so no task outlives its scope.
struct Task<T> {
    priv *u8 h;
}

impl<T> Task<T> {
    fn done(view self) : bool -> taskDone(self.h);

    fn cancel(view self) -> unsafe {
        core.atomicStore(mem.addr(mem.cast<TaskBlock>(self.h)[0].cancelled), 1);
    };

    fn clone(view self) : Task<T> -> unsafe {
        let t = mem.cast<TaskBlock>(self.h);
        core.atomicAdd(mem.addr(t[0].handles), 1);
        core.atomicAdd(mem.addr(t[0].refs), 1);
        Task<T> { h: self.h }
    };

    fn drop(ref self) -> unsafe {
        let t = mem.cast<TaskBlock>(self.h);
        if core.atomicAdd(mem.addr(t[0].handles), -1) == 1 {
            if core.atomicLoad(mem.addr(t[0].state)) == 0 {
                core.atomicStore(mem.addr(t[0].cancelled), 1);
                taskJoin(self.h);
            }
        }
        taskUnref(t);
    };
}

// all waits for two fallible tasks and returns both results, or the first error.
async fn all<A, B, E>(Task<A ! E> a, Task<B ! E> b) : (A, B) ! E -> {
    let ra = await a;
    let rb = await b;
    (ra?, rb?)
}

// join waits for two tasks and returns both results.
async fn join<A, B>(Task<A> a, Task<B> b) : (A, B) -> {
    let ra = await a;
    let rb = await b;
    (ra, rb)
}

// race waits until either task finishes and returns its index (0 or 1).
async fn race<A, B>(Task<A> a, Task<B> b) : int -> {
    loop {
        if a.done() { return 0; }
        if b.done() { return 1; }
        sleepRaw(200000);
    }
}

// timeout is a task that finishes after d.
fn timeout(Duration d) : Task<bool> -> spawn sleep(d);

// ---------------------------------------------------------------- Atomic

struct AtomicCell {
    int rc;
    int v;
}

// Atomic<T>: an integer shared between threads. Copies share the cell.
struct Atomic<T> {
    priv *AtomicCell p;
}

impl<T: Int> Atomic<T> {
    fn new(T v) : Atomic<T> -> unsafe {
        let p = mem.alloc<AtomicCell>(1);
        mem.write(p, 0, AtomicCell { rc: 1, v: int(v) });
        Atomic<T> { p: p }
    };
    fn load(view self) : T -> unsafe { T.wrap(core.atomicLoad(mem.addr(self.p[0].v))) };
    fn store(view self, T v) -> unsafe { core.atomicStore(mem.addr(self.p[0].v), int(v)); };
    fn add(view self, T d) : T -> unsafe { T.wrap(core.atomicAdd(mem.addr(self.p[0].v), int(d))) };
    fn sub(view self, T d) : T -> unsafe { T.wrap(core.atomicAdd(mem.addr(self.p[0].v), 0 - int(d))) };
    fn swap(view self, T v) : T -> unsafe { T.wrap(core.atomicXchg(mem.addr(self.p[0].v), int(v))) };
    fn compareSwap(view self, T expect, T v) : bool -> unsafe { core.atomicCas(mem.addr(self.p[0].v), int(expect), int(v)) };
    fn clone(view self) : Atomic<T> -> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Atomic<T> { p: self.p }
    };
    fn drop(ref self) -> unsafe {
        if core.atomicAdd(mem.addr(self.p[0].rc), -1) == 1 { mem.free(self.p); }
    };
    fn format(view self, ref StrBuf b, str spec) -> core.fmt(ref b, self.load(), spec);
}

// ---------------------------------------------------------------- Mutex

struct MutexBox<T> {
    int rc;
    Sync sync;
    T value;
}

// Mutex<T>: a value guarded by a lock. Copies share the value.
struct Mutex<T> {
    priv *MutexBox<T> p;
}

impl<T> Mutex<T> {
    fn new(T v) : Mutex<T> -> unsafe {
        let p = mem.alloc<MutexBox<T>>(1);
        mem.write(p, 0, MutexBox<T> { rc: 1, sync: syncNew(), value: mem.take(v) });
        Mutex<T> { p: p }
    };

    // lock runs f with exclusive access to the value.
    fn lock(view self, fn(ref T) f) -> unsafe {
        syncLock(self.p[0].sync);
        f(ref self.p[0].value);
        syncUnlock(self.p[0].sync);
    };

    fn get(view self) : T -> unsafe {
        syncLock(self.p[0].sync);
        let v = self.p[0].value;
        syncUnlock(self.p[0].sync);
        v
    };

    fn set(view self, T v) -> unsafe {
        syncLock(self.p[0].sync);
        mem.drop(mem.addr(self.p[0].value), 0);
        mem.write(mem.addr(self.p[0].value), 0, mem.take(v));
        syncUnlock(self.p[0].sync);
    };

    fn clone(view self) : Mutex<T> -> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Mutex<T> { p: self.p }
    };

    fn drop(ref self) -> unsafe {
        if core.atomicAdd(mem.addr(self.p[0].rc), -1) == 1 {
            mem.drop(mem.addr(self.p[0].value), 0);
            syncFree(self.p[0].sync);
            mem.free(self.p);
        }
    };
}

// ---------------------------------------------------------------- Chan

struct ChanBox<T> {
    int rc;
    Sync sync;
    *T buf;
    int cap;
    int head;
    int count;
    bool closed;
}

// Chan<T>: a bounded multi-producer multi-consumer queue. Copies share it.
// `for x in ch` receives until the channel is closed and empty.
struct Chan<T> {
    priv *ChanBox<T> p;
}

impl<T> Chan<T> {
    fn new(int capacity = 64) : Chan<T> -> unsafe {
        let cap = capacity < 1 ? 1 : capacity;
        let p = mem.alloc<ChanBox<T>>(1);
        mem.write(p, 0, ChanBox<T> { rc: 1, sync: syncNew(), buf: mem.alloc<T>(cap), cap: cap, head: 0, count: 0, closed: false });
        Chan<T> { p: p }
    };

    // send blocks while the channel is full; false if it is closed.
    fn send(view self, T v) : bool -> unsafe {
        let c = self.p;
        syncLock(c[0].sync);
        while c[0].count == c[0].cap && !c[0].closed {
            if taskCancelled() {
                syncUnlock(c[0].sync);
                return false;
            }
            syncWaitFor(c[0].sync, 20000000);
        }
        if c[0].closed {
            syncUnlock(c[0].sync);
            return false;
        }
        let at = (c[0].head + c[0].count) % c[0].cap;
        mem.write(c[0].buf, at, mem.take(v));
        c[0].count += 1;
        syncNotify(c[0].sync);
        syncUnlock(c[0].sync);
        true
    };

    // recv blocks until a value arrives; null once closed and drained.
    fn recv(view self) : T? -> unsafe {
        let c = self.p;
        syncLock(c[0].sync);
        while c[0].count == 0 && !c[0].closed {
            if taskCancelled() {
                syncUnlock(c[0].sync);
                return null;
            }
            syncWaitFor(c[0].sync, 20000000);
        }
        if c[0].count == 0 {
            syncUnlock(c[0].sync);
            return null;
        }
        let v = mem.read(c[0].buf, c[0].head);
        c[0].head = (c[0].head + 1) % c[0].cap;
        c[0].count -= 1;
        syncNotify(c[0].sync);
        syncUnlock(c[0].sync);
        v
    };

    fn tryRecv(view self) : T? -> unsafe {
        let c = self.p;
        syncLock(c[0].sync);
        if c[0].count == 0 {
            syncUnlock(c[0].sync);
            return null;
        }
        let v = mem.read(c[0].buf, c[0].head);
        c[0].head = (c[0].head + 1) % c[0].cap;
        c[0].count -= 1;
        syncNotify(c[0].sync);
        syncUnlock(c[0].sync);
        v
    };

    fn close(view self) -> unsafe {
        syncLock(self.p[0].sync);
        self.p[0].closed = true;
        syncNotify(self.p[0].sync);
        syncUnlock(self.p[0].sync);
    };

    fn len(view self) : int -> unsafe { self.p[0].count };

    fn next(ref self) : T? -> self.recv();

    fn clone(view self) : Chan<T> -> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Chan<T> { p: self.p }
    };

    fn drop(ref self) -> unsafe {
        let c = self.p;
        if core.atomicAdd(mem.addr(c[0].rc), -1) == 1 {
            while c[0].count > 0 {
                mem.drop(c[0].buf, c[0].head);
                c[0].head = (c[0].head + 1) % c[0].cap;
                c[0].count -= 1;
            }
            mem.free(c[0].buf);
            syncFree(c[0].sync);
            mem.free(c);
        }
    };
}

// ---------------------------------------------------------------- Arena

struct ArenaState {
    *u8 base;
    int cap;
    int used;
}

// Arena: bump allocation for per-frame / per-level data. Everything
// allocated from it is released at once by reset() or free(). Values that
// need drop glue (strings, lists) cannot live in an arena.
struct Arena {
    priv *ArenaState s;
}

impl Arena {
    fn new(int bytes) : Arena -> unsafe {
        let s = mem.alloc<ArenaState>(1);
        let cap = bytes < 16 ? 16 : bytes;
        let base = calloc(1, cap + 16);
        if mem.isNull(base) { panic("arena: out of memory ({cap} bytes)"); }
        mem.write(s, 0, ArenaState { base: base, cap: cap, used: 0 });
        Arena { s: s }
    };

    // alloc returns n zeroed elements.
    fn alloc<T>(view self, int n) : Slice<T> -> unsafe {
        if mem.needsDrop<T>() { panic("arena: {core.typeName<T>()} needs drop glue and cannot live in an arena"); }
        let st = self.s;
        let al = mem.align<T>();
        var off = (st[0].used + al - 1) / al * al;
        let size = mem.size<T>() * n;
        if off + size > st[0].cap {
            panic("arena: out of memory (need {off + size} bytes, have {st[0].cap})");
        }
        let p = mem.offset(st[0].base, off);
        memset(p, 0, size);
        st[0].used = off + size;
        Slice<T>.fromRaw(mem.cast<T>(p), n)
    };

    fn used(view self) : int -> unsafe { self.s[0].used };
    fn capacity(view self) : int -> unsafe { self.s[0].cap };

    // reset makes all memory available again in O(1).
    fn reset(view self) -> unsafe { self.s[0].used = 0; };

    fn free(view self) -> unsafe {
        if !mem.isNull(self.s[0].base) {
            free(self.s[0].base);
            self.s[0].base = mem.null<u8>();
        }
    };
}
