// os on Linux: where environ is, and /proc/self/exe.

import std.io.fs;

// OS is the operating system the program was built for (see os.bi).
const OS = "linux";

@cname("dlsym") extern c fn c_dlsym(*u8 handle, *u8 name) : *u8;

// environ is a data symbol: dlsym finds it where an extern declaration
// cannot (bic has no extern variables yet).
fn environ() : **u8 unsafe {
    let p = c_dlsym(mem.null<u8>(), "environ".cstr());
    if mem.isNull(p) { return mem.null<*u8>(); }
    mem.cast<**u8>(p)[0]
}

fn sysExePath() : str ! fs.IoError { fs.readLink("/proc/self/exe") }

// statusKb is the bytes of a /proc/self/status line "Name:   123 kB".
fn statusKb(view str line) : int {
    let colon = line.find(":") ?? 0;
    var v = line.sub(colon + 1, line.len()).trim();
    if v.endsWith(" kB") { v = v.sub(0, v.len() - 3).trim(); }
    match v.parseInt() {
        Ok(n) => n * 1024,
        Err(e) => -1,
    }
}

// MallInfo2 is glibc's struct mallinfo2: ten size_t.
struct MallInfo2 {
    u64 arena;      // the main arena's bytes from sbrk
    u64 ordblks;
    u64 smblks;
    u64 hblks;
    u64 hblkhd;     // bytes in blocks mmapped one each
    u64 usmblks;
    u64 fsmblks;
    u64 uordblks;   // bytes allocated in the arenas
    u64 fordblks;   // bytes free in the arenas
    u64 keepcost;
}

type MallInfo2Fn = extern c fn() : MallInfo2;

fn sysMemStats() : MemStats unsafe {
    var st = MemStats { resident: -1, peakResident: -1, cHeapInUse: -1, cHeapMapped: -1 };
    // VmRSS and VmHWM (its high-water mark, of this program's memory:
    // getrusage's maxrss carries over the program that exec'd it), in kB
    match fs.readText("/proc/self/status") {
        Ok(t) => {
            for line in t.lines() {
                if line.startsWith("VmRSS:") { st.resident = statusKb(line); }
                if line.startsWith("VmHWM:") { st.peakResident = statusKb(line); }
            }
        },
        Err(e) => {},
    }
    let f = c_dlsym(mem.null<u8>(), "mallinfo2".cstr());
    if !mem.isNull(f) {
        let mi = core.bitcast<MallInfo2Fn>(f)();
        st.cHeapInUse = int(mi.uordblks + mi.hblkhd);
        st.cHeapMapped = int(mi.arena + mi.hblkhd);
    }
    st
}
