// BismuthAllocator under the task scheduler on Windows (#435): thousands
// of tasks that each allocate and then park share their workers' heaps,
// one per thread as with Linux's pthread key, instead of a heap (a 4 MiB
// segment or more, committed) per task's fiber. The heaps in use stay
// about the worker count, private bytes stay far below a heap per task,
// the tasks find their memory intact when they wake (perhaps on another
// worker), and threads that end hand their heaps to the next one (the PE
// TLS callback). Run with -v for the numbers on stderr.

import std.os;

@allocator
struct Heaps {
    fn alloc(int size) : *u8 unsafe { BismuthAllocator.alloc(size) }
    fn allocZeroed(int size) : *u8 unsafe { BismuthAllocator.allocZeroed(size) }
    fn realloc(*u8 p, int size) : *u8 unsafe { BismuthAllocator.realloc(p, size) }
    fn free(*u8 p) unsafe { BismuthAllocator.free(p); }
}

@link("kernel32") @cname("GetCurrentProcess") extern c fn currentProcess() : *u8;
@link("kernel32") @cname("K32GetProcessMemoryInfo") extern c fn processMemoryInfo(*u8 process, *u8 counters, u32 cb) : i32;

const WORKERS = 4;
const TASKS = 4000;
const THREADS = 32;
const ITEMS = 512;                 // 4 KiB of ints a task holds while parked
const HEAP_LIMIT = 2 * WORKERS + 4; // the workers, main, the monitor and a few spare
const PRIVATE_LIMIT = 1073741824;  // 1 GiB; a heap per task would be over 16 GiB

// privateBytes is the process's commit charge: PrivateUsage of
// PROCESS_MEMORY_COUNTERS_EX (80 bytes; cb first, PrivateUsage at 72).
fn privateBytes() : int {
    unsafe {
        var [10]int c;
        c[0] = 80;
        if processMemoryInfo(currentProcess(), mem.cast<u8>(mem.addr(c)), 80) == 0 { return -1; }
        c[9]
    }
}

fn heapsInUse() : int { unsafe { BismuthAllocator.heapsInUse() } }
fn heapsMade() : int { unsafe { BismuthAllocator.heapsMade() } }

// holder allocates, parks on the gate until main closes it, then checks
// what it allocated and allocates again, wherever it woke.
fn holder(int id, Chan<int> gate, Atomic<int> parked) : int {
    var List<int> xs = List<int>();
    for i in 0..ITEMS { ref xs.push(id * 1000 + i); }
    let name = "task-{id}";
    parked.add(1);
    let got = gate.recv();
    var sum = 0;
    for x in xs { sum += x; }
    var List<int> ys = List<int>();
    for i in 0..ITEMS / 4 { ref ys.push(i); }
    yieldNow();
    let ok = got == null && sum == id * 1000 * ITEMS + ITEMS * (ITEMS - 1) / 2 && name == "task-{id}" && ys.sum() == (ITEMS / 4) * (ITEMS / 4 - 1) / 2;
    ok ? 1 : 0
}

fn threadsDone() : *int unsafe { core.static<int>("test.threadsDone") }

// shortLived runs on a thread of its own: it allocates, and ends.
fn shortLived() {
    var List<str> xs = List<str>();
    for i in 0..200 { ref xs.push("block {i}"); }
    unsafe { core.atomicAdd(threadsDone(), xs.len() == 200 ? 1 : 0); }
}

// waitFor polls cond every millisecond for up to two seconds.
fn waitFor(fn() : bool cond) : bool {
    for i in 0..2000 {
        if cond() { return true; }
        sleep(1.ms);
    }
    cond()
}

fn main() {
    let verbose = os.args().len() > 1 && os.args()[1] == "-v";
    assert(os.setWorkers(WORKERS), "setWorkers");
    let private0 = privateBytes();

    let gate = Chan<int>(1);
    let parked = Atomic<int>(0);
    var tasks = List<Task<int>>();
    for i in 0..TASKS { ref tasks.push(spawn holder(i, gate, parked)); }
    let allParked = waitFor(() => parked.load() == TASKS);
    sleep(50.ms);
    let heaps = heapsInUse();
    let private1 = privateBytes();
    let grown = private1 - private0;
    let heapsOk = heaps >= 1 && heaps <= HEAP_LIMIT;
    let privateOk = private0 > 0 && private1 > 0 && grown < PRIVATE_LIMIT;
    if verbose || !allParked || !heapsOk || !privateOk {
        eprint("parked {parked.load()} of {TASKS}; heaps in use {heaps}, made {heapsMade()}; private bytes {private0} -> {private1} (+{grown / 1048576} MiB)");
    }
    print("{TASKS} tasks allocated and parked on {WORKERS} workers: {allParked}");
    print("heaps in use about the worker count, not the task count: {heapsOk}");
    print("private bytes grew less than 1 GiB: {privateOk}");

    gate.close();
    var woke = 0;
    for t in tasks { woke += await t; }
    let after = heapsInUse();
    if verbose || after > HEAP_LIMIT { eprint("after the tasks: heaps in use {after}, made {heapsMade()}"); }
    print("{woke} tasks woke with their memory intact");
    print("heaps in use after they finished about the worker count: {after <= HEAP_LIMIT}");

    // each thread's heap goes back to the pool when it ends, and the next
    // thread takes it over: the heaps in use come back down, and no more
    // are made than the first thread's
    let base = heapsInUse();
    let made0 = heapsMade();
    var handed = true;
    for i in 0..THREADS {
        unsafe { startThread(() => shortLived()); }
        let n = i + 1;
        let ran = waitFor(() => unsafe { core.atomicLoad(threadsDone()) } == n);
        if !ran || !waitFor(() => heapsInUse() <= base) { handed = false; }
    }
    let made = heapsMade() - made0;
    if verbose || !handed || made > 2 { eprint("short-lived threads: heaps in use {heapsInUse()} (before {base}), made {made}"); }
    print("{THREADS} short-lived threads gave their heaps back: {handed}");
    print("the next thread took each one over: {made <= 2}");
}
