// Linux numbers for sys_unix.bi.

const CLOCK_REALTIME = 0;
const CLOCK_MONOTONIC = 1;
const SC_NPROCESSORS_ONLN = 84;
const SC_PAGESIZE = 30;

@cname("__errno_location") extern c fn errnoPtr() : *i32;

fn sysInit() {}

// rawLock guards stdout: a zeroed pthread mutex is a ready one on Linux.
fn rawLock(*u8 m) unsafe { pthread_mutex_lock(m); }
fn rawUnlock(*u8 m) unsafe { pthread_mutex_unlock(m); }

// BismuthAllocator maps memory with these flags
const MAP_PRIVATE_ANON = 34;    // MAP_PRIVATE | MAP_ANONYMOUS
