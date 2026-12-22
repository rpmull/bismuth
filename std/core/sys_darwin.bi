// macOS numbers for sys_unix.bi.

const CLOCK_REALTIME = 0;
const CLOCK_MONOTONIC = 6;
const SC_NPROCESSORS_ONLN = 58;
const SC_PAGESIZE = 29;
// the stack of a thread std starts with no size asked: macOS gives a
// secondary thread 512 KB, so 8 MB, as Linux's default is (issue 710)
const THREAD_STACK_DEFAULT = 8388608;

@cname("__error") extern c fn errnoPtr() : *i32;

fn sysInit() {}

// cpuAffinityCount: macOS has no affinity masks to narrow cpuCount.
fn cpuAffinityCount() : int { 0 }

// rawLock guards stdout. A zeroed pthread mutex is not a valid one on
// macOS (it needs its signature word), so this is a small spin lock.
fn rawLock(*u8 m) unsafe {
    let p = mem.cast<int>(m);
    while !core.atomicCas(p, 0, 1) { sched_yield(); }
}
fn rawUnlock(*u8 m) unsafe { core.atomicStore(mem.cast<int>(m), 0); }

// BismuthAllocator maps memory with these flags
const MAP_PRIVATE_ANON = 4098;  // MAP_PRIVATE | MAP_ANONYMOUS
const MADV_NOHUGEPAGE = 0;      // macOS has no transparent huge pages
// pages given back: MADV_FREE_REUSABLE, as MADV_DONTNEED leaves them in the footprint
// (compressed, never freed: issue 744); MADV_FREE_REUSE counts them again before reuse
const MADV_GIVE_BACK = 7;
const MADV_TAKE_BACK = 8;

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
