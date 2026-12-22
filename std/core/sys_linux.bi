// Linux numbers for sys_unix.bi.

const CLOCK_REALTIME = 0;
const CLOCK_MONOTONIC = 1;
const SC_NPROCESSORS_ONLN = 84;
const SC_PAGESIZE = 30;
// the stack of a thread std starts with no size asked: 0, the system's
// default (the stack ulimit, 8 MB on most systems)
const THREAD_STACK_DEFAULT = 0;

@cname("__errno_location") extern c fn errnoPtr() : *i32;

fn sysInit() {}

extern c fn sched_getaffinity(i32 pid, int size, *u8 mask) : i32;

// cpuAffinityCount is how many CPUs the calling thread's affinity mask
// allows (sched_getaffinity, up to 1024 CPUs), or 0 when it can't tell.
fn cpuAffinityCount() : int unsafe {
    var mask = [0; 16];
    if sched_getaffinity(0, 128, mem.cast<u8>(mem.addr(mask))) != 0 { return 0; }
    var n = 0;
    for w in mask {
        var v = w;
        while v != 0 {
            v = v & (v - 1);
            n += 1;
        }
    }
    n
}

// rawLock guards stdout: a zeroed pthread mutex is a ready one on Linux.
fn rawLock(*u8 m) unsafe { pthread_mutex_lock(m); }
fn rawUnlock(*u8 m) unsafe { pthread_mutex_unlock(m); }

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
