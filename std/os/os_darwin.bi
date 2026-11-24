// os on macOS: where environ is, and _NSGetExecutablePath.

import std.io.fs;

// OS is the operating system the program was built for (see os.bi).
const OS = "macos";

@cname("_NSGetEnviron") extern c fn c_nsGetEnviron() : ***u8;

fn environ() : **u8 unsafe { c_nsGetEnviron()[0] }

@cname("_NSGetExecutablePath") extern c fn c_nsGetExecutablePath(*u8 buf, *u32 size) : i32;

// sysExePath asks dyld for the path the program was started by (which
// may hold symbolic links and ".."), growing the buffer to the size it
// reports, then resolves it with realpath (keeping dyld's path when that
// fails).
fn sysExePath() : str ! fs.IoError unsafe {
    var u32 n = 1024;
    loop {
        let cap = n;
        let buf = core.malloc(int(cap));
        if c_nsGetExecutablePath(buf, mem.addr(n)) == 0 {
            let p = core.strFromBytes(buf, core.strlen(buf));
            core.free(buf);
            return fs.realPath(p).or(p);
        }
        core.free(buf);
        if n <= cap { n = cap * 2; }
    }
}

@cname("proc_pid_rusage") extern c fn c_procPidRusage(i32 pid, i32 flavor, *u8 info) : i32;
@cname("malloc_zone_statistics") extern c fn c_mallocZoneStatistics(*u8 zone, *u8 stats) : void;

fn sysMemStats() : MemStats unsafe {
    var st = MemStats { resident: -1, peakResident: -1, cHeapInUse: -1, cHeapMapped: -1 };
    // rusage_info_v0: a 16-byte uuid, then u64s, ri_resident_size the
    // seventh of them
    var [12]u64 ri;
    if c_procPidRusage(getpid(), 0, mem.cast<u8>(mem.addr(ri))) == 0 { st.resident = int(ri[8]); }
    st.peakResident = maxRss();
    // malloc_statistics_t: blocks_in_use (u32), size_in_use, max_size_in_use,
    // size_allocated (size_t); a null zone sums every zone
    var [4]u64 ms;
    c_mallocZoneStatistics(mem.null<u8>(), mem.cast<u8>(mem.addr(ms)));
    st.cHeapInUse = int(ms[1]);
    st.cHeapMapped = int(ms[3]);
    st
}
