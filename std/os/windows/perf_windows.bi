// Machine figures (kernel32): CPU time and usage, memory, disk space and
// uptime, for status pages and health checks.

@link("kernel32") extern c fn GetSystemTimes(*u64 idle, *u64 kernel, *u64 user) : i32;
@link("kernel32") extern c fn GlobalMemoryStatusEx(*u8 status) : i32;
@link("kernel32") extern c fn GetDiskFreeSpaceExW(*u16 dir, *u64 availToCaller, *u64 total, *u64 free) : i32;
@link("kernel32") extern c fn GetTickCount64() : u64;

// CpuTimes is the time all CPUs together have spent since boot, in
// 100-nanosecond ticks. kernel includes idle, as GetSystemTimes reports it.
struct CpuTimes {
    int idle;
    int kernel;
    int user;
}

fn cpuTimes() : CpuTimes ! WinError unsafe {
    var u64 idle = 0;
    var u64 kernel = 0;
    var u64 user = 0;
    if GetSystemTimes(mem.addr(idle), mem.addr(kernel), mem.addr(user)) == 0 { return lastError("GetSystemTimes"); }
    CpuTimes { idle: int(idle), kernel: int(kernel), user: int(user) }
}

// cpuUsage is the share of CPU time spent busy between two samples, from
// 0.0 to 1.0: sample, wait a while, sample again.
fn cpuUsage(view CpuTimes before, view CpuTimes after) : f64 {
    let total = (after.kernel - before.kernel) + (after.user - before.user);
    let idle = after.idle - before.idle;
    if total <= 0 { return 0.0; }
    let busy = total - idle;
    busy <= 0 ? 0.0 : f64(busy) / f64(total)
}

// MemoryStatus is GlobalMemoryStatusEx, in bytes.
struct MemoryStatus {
    int load;               // percent of physical memory in use
    int totalPhys;
    int availPhys;
    int totalPageFile;      // the commit limit: physical memory plus page files
    int availPageFile;
    int totalVirtual;       // this process's address space
    int availVirtual;
}

fn memoryStatus() : MemoryStatus ! WinError unsafe {
    // MEMORYSTATUSEX: dwLength, dwMemoryLoad, then seven u64s; 64 bytes
    var [8]u64 raw;
    let p = mem.cast<u8>(mem.addr(raw));
    memset(p, 0, 64);
    mem.cast<u32>(p)[0] = 64;
    if GlobalMemoryStatusEx(p) == 0 { return lastError("GlobalMemoryStatusEx"); }
    MemoryStatus {
        load: int(mem.cast<u32>(p)[1]),
        totalPhys: int(raw[1]),
        availPhys: int(raw[2]),
        totalPageFile: int(raw[3]),
        availPageFile: int(raw[4]),
        totalVirtual: int(raw[5]),
        availVirtual: int(raw[6]),
    }
}

// DiskSpace is the space on the volume holding a directory, in bytes.
struct DiskSpace {
    int total;
    int free;
    int available;  // free for this user, after quotas
}

// diskSpace reports the space on the volume holding dir ("C:\\", a UNC
// share, or any directory on the volume).
fn diskSpace(str dir) : DiskSpace ! WinError unsafe {
    let w = wide(dir);
    var u64 avail = 0;
    var u64 total = 0;
    var u64 free = 0;
    if GetDiskFreeSpaceExW(w.asSlice().data(), mem.addr(avail), mem.addr(total), mem.addr(free)) == 0 {
        return lastError("GetDiskFreeSpaceExW {dir}");
    }
    DiskSpace { total: int(total), free: int(free), available: int(avail) }
}

// uptimeMs is the time since boot, in milliseconds (GetTickCount64).
fn uptimeMs() : int unsafe { int(GetTickCount64()) }
