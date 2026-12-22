// Runtime pieces for the ESP32 chips, which run a program without an
// operating system. Two kinds of program use them: one of its own
// (run_espbare.bi: started by the bootloader, with the whole chip) and a
// library in an ESP-IDF project (run_espidf.bi: with the C library,
// FreeRTOS and drivers of that project).
//
// There is one thread, so a wait runs the scheduler's tasks meanwhile
// (espRound, sched_esp.bi). Interrupts are the only thing that comes
// between two instructions: a lock here turns them off for a moment.

// the runtime's cells (rt.esp):
//   [0] 1 once something woke the program from its wait
//   [1] errno          [2] the clock's last high word and value
//   [3] tasks' stack size, 0: the default
//   [4] how many keys there are   [5] unix time less the clock's, ns
//   [6] the hook a trap calls (std.esp's interrupts)
//   [7] the FreeRTOS task that waits   [8] 1 when no USB host reads
//   [9] the random numbers of a chip without a generator
//   [10] [11] the main stack's end and start
fn espCells() : *int unsafe { mem.cast<int>(core.static<[16]int>("rt.esp")) }

// interrupts off, and as they were
@cname("__bi_irq_save") extern c fn espIrqSave() : u32;
@cname("__bi_irq_restore") extern c fn espIrqRestore(u32 s);

// a device's register
fn espGet(int addr) : u32 unsafe { core.atomicLoad(core.bitcast<*u32>(addr)) }
fn espPut(int addr, u32 v) unsafe { core.atomicStore(core.bitcast<*u32>(addr), v); }
fn espSet(int addr, u32 bits) unsafe { espPut(addr, espGet(addr) | bits); }
fn espClear(int addr, u32 bits) unsafe { espPut(addr, espGet(addr) & ~bits); }

// ---------------------------------------------------------------- atomics

// The operations on 64 bits, and on 32 where there is no instruction: with
// interrupts off (and, in a library, the other processor kept out).

@cname("__atomic_load_8") export c fn espLoad8(*u32 p, i32 order) : u64 unsafe {
    let s = espEnter();
    let lo = p[0];
    let hi = p[1];
    espLeave(s);
    (u64(hi) << 32) | u64(lo)
}

@cname("__atomic_store_8") export c fn espStore8(*u32 p, u64 v, i32 order) unsafe {
    let s = espEnter();
    p[0] = u32.wrap(v);
    p[1] = u32.wrap(v >> 32);
    espLeave(s);
}

@cname("__atomic_fetch_add_8") export c fn espAdd8(*u64 p, u64 v, i32 order) : u64 unsafe {
    let s = espEnter();
    let old = p[0];
    p[0] = old + v;
    espLeave(s);
    old
}

@cname("__atomic_exchange_8") export c fn espXchg8(*u64 p, u64 v, i32 order) : u64 unsafe {
    let s = espEnter();
    let old = p[0];
    p[0] = v;
    espLeave(s);
    old
}

@cname("__sync_bool_compare_and_swap_8") export c fn espCas8(*u64 p, u64 want, u64 v) : i32 unsafe {
    let s = espEnter();
    let same = p[0] == want;
    if same { p[0] = v; }
    espLeave(s);
    same ? 1 : 0
}

@cname("__bi_atomic_add32") export c fn espAdd32(*u32 p, u32 v) : u32 unsafe {
    let s = espEnter();
    let old = p[0];
    p[0] = old + v;
    espLeave(s);
    old
}

@cname("__bi_atomic_xchg32") export c fn espXchg32(*u32 p, u32 v) : u32 unsafe {
    let s = espEnter();
    let old = p[0];
    p[0] = v;
    espLeave(s);
    old
}

@cname("__bi_atomic_add16") export c fn espAdd16(*u16 p, u32 v) : u32 unsafe {
    let s = espEnter();
    let old = p[0];
    p[0] = old + u16.wrap(v);
    espLeave(s);
    u32(old)
}

@cname("__bi_atomic_xchg16") export c fn espXchg16(*u16 p, u32 v) : u32 unsafe {
    let s = espEnter();
    let old = p[0];
    p[0] = u16.wrap(v);
    espLeave(s);
    u32(old)
}

@cname("__bi_atomic_cas16") export c fn espCas16(*u16 p, u32 want, u32 v) : u32 unsafe {
    let s = espEnter();
    let same = u32(p[0]) == want;
    if same { p[0] = u16.wrap(v); }
    espLeave(s);
    same ? 1 : 0
}

@cname("__bi_atomic_add8") export c fn espAdd1(*u8 p, u32 v) : u32 unsafe {
    let s = espEnter();
    let old = p[0];
    p[0] = old + u8.wrap(v);
    espLeave(s);
    u32(old)
}

@cname("__bi_atomic_xchg8") export c fn espXchg1(*u8 p, u32 v) : u32 unsafe {
    let s = espEnter();
    let old = p[0];
    p[0] = u8.wrap(v);
    espLeave(s);
    u32(old)
}

@cname("__bi_atomic_cas8") export c fn espCas1(*u8 p, u32 want, u32 v) : u32 unsafe {
    let s = espEnter();
    let same = u32(p[0]) == want;
    if same { p[0] = u8.wrap(v); }
    espLeave(s);
    same ? 1 : 0
}

// ---------------------------------------------------------------- sync

// One thread: a lock is always free, and a wait lets the tasks run.
fn syncNew() : Sync { Sync { mu: mem.null<u8>(), cv: mem.null<u8>() } }
fn syncLock(view Sync s) {}
fn syncUnlock(view Sync s) {}
fn syncWait(view Sync s) unsafe { espRound(-1); }
fn syncWaitFor(view Sync s, int ns) unsafe { espRound(ns < 0 ? 0 : ns); }
fn syncNotify(view Sync s) unsafe { pollWake(); }
fn syncNotifyOne(view Sync s) unsafe { pollWake(); }
fn syncFree(view Sync s) {}
fn rawLock(*u8 m) {}
fn rawUnlock(*u8 m) {}

// ---------------------------------------------------------------- time

// unixNanos is right once the program set it (std.esp's clock, from the
// network or a clock chip); until then it counts from 1970.
fn unixNanos() : int unsafe { nowNanos() + espCells()[5] }

// sleepRaw waits, and the tasks run meanwhile.
fn sleepRaw(int ns) unsafe {
    let end = nowNanos() + ns;
    loop {
        let left = end - nowNanos();
        if left <= 0 { return; }
        if inTask() || left < 20000 {
            while nowNanos() < end {}
            return;
        }
        espRound(left);
    }
}

fn cpuCount() : int { 1 }
fn sysYield() {}

// ---------------------------------------------------------------- threads

const THREAD_STACK_DEFAULT = 0;

fn espFatal(str msg) unsafe {
    writeAll(2, core.strData(msg), core.strLen(msg));
    writeAll(2, core.strData("\n"), 1);
    abort();
}

fn threadStart(int which, *u8 arg) unsafe { threadStartStack(which, arg, 0); }

// the scheduler's one worker is the program's thread (espRound runs it)
fn threadStartStack(int which, *u8 arg, int stack) unsafe {
    if which == 2 {
        let w = mem.cast<Worker>(arg);
        if w[0].id == 0 { tlsSet(arg); }
        return;
    }
    if which == 4 { espFatal("startThread: a program for an ESP32 has one thread; spawn a task"); }
}

fn threadSpawnFn(*u8 arg, int stack) unsafe { espFatal("startThread: a program for an ESP32 has one thread; spawn a task"); }

// thread-local values: [0] the task slot, [1] set once it exists, [2 + k]
// key k's
const ESP_KEYS = 14;

fn tlsCell() : *int unsafe { mem.cast<int>(core.static<[16]int>("rt.esptls")) }
fn tlsInit() unsafe { tlsCell()[1] = 1; }
fn tlsReady() : bool unsafe { tlsCell()[1] != 0 }
fn tlsGet() : *u8 unsafe { bitsPtr(tlsCell()[0]) }
fn tlsSet(*u8 v) unsafe { tlsCell()[0] = ptrBits(v); }

fn espKeyNew() : int unsafe {
    let c = espCells();
    if c[4] + 1 >= ESP_KEYS { espFatal("too many thread-local keys"); }
    c[4] += 1;
    c[4]
}

fn trapKeyNew() : int unsafe { espKeyNew() }
fn trapKeyGet(int key) : *u8 unsafe { bitsPtr(tlsCell()[1 + key]) }
fn trapKeySet(int key, *u8 v) unsafe { tlsCell()[1 + key] = ptrBits(v); }
fn heapTlsNew(*u8 dtor) : int unsafe { espKeyNew() }
fn heapTlsGet(int key) : *u8 unsafe { bitsPtr(tlsCell()[1 + key]) }
fn heapTlsSet(int key, *u8 v) unsafe { tlsCell()[1 + key] = ptrBits(v); }

// ---------------------------------------------------------------- BismuthAllocator

fn heapOsMap(int n, int align) : *u8 unsafe {
    let raw = calloc(1, n + align);
    if mem.isNull(raw) { return raw; }
    core.bitcast<*u8>((core.bitcast<int>(raw) + align - 1) & (0 - align))
}

fn heapOsUnmap(*u8 p, int n) {}
fn heapOsNoHuge(*u8 p, int n) {}
fn heapOsDiscard(*u8 p, int n) {}
fn heapOsDecommit(*u8 p, int n) {}
fn heapOsCommit(*u8 p, int n) : bool { true }
fn heapOsPageSize() : int { 4096 }

// numbers std's portable code names on every target
const CLOCK_REALTIME = 0;
const CLOCK_MONOTONIC = 1;
const SC_NPROCESSORS_ONLN = 84;
const SC_PAGESIZE = 30;
const MAP_PRIVATE_ANON = 34;
const MADV_NOHUGEPAGE = 0;
const MADV_GIVE_BACK = 4;
const MADV_TAKE_BACK = 0;

const OUT_CAP = 256;
const RT_MAXW = 2;
const RT_RQ = 64;
// whether tables made at run time are too large for the memory there is
const RT_SMALL = true;
