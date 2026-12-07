// os on the web: the runtime emulates Linux's environ, /proc/self/exe and
// /proc/self/status (runtime.js).

import std.io.fs;

// OS is the operating system the program was built for (see os.bi).
const OS = "web";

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

// ---------------------------------------------------------------- as on Unix (os_unix.bi, which os_web.bi stands in for)

extern c fn getpid() : i32;
extern c fn gethostname(*u8 buf, int n) : i32;
@cname("setenv") extern c fn c_setenv(*u8 name, *u8 value, i32 overwrite) : i32;
@cname("unsetenv") extern c fn c_unsetenv(*u8 name) : i32;
@cname("getcwd") extern c fn c_getcwd(*u8 buf, u64 size) : *u8;
@cname("chdir") extern c fn c_chdir(*u8 path) : i32;

@cname("getrusage") extern c fn c_getrusage(i32 who, *u8 usage) : i32;

// maxRss is getrusage(RUSAGE_SELF)'s ru_maxrss, after the two timevals;
// kilobytes on Linux, bytes on macOS.
fn maxRss() : int unsafe {
    var [18]int ru;
    if c_getrusage(0, mem.cast<u8>(mem.addr(ru))) != 0 { return -1; }
    ru[4]
}

fn sysPid() : int { int(getpid()) }

fn sysHostname() : str unsafe {
    var [256]u8 buf;
    let p = mem.cast<u8>(mem.addr(buf));
    gethostname(p, 255);
    core.strFromBytes(p, core.strlen(p))
}

fn sysEnv(view str name) : str? unsafe {
    let p = core.getenv(name.cstr());
    if mem.isNull(p) { return null; }
    core.strFromBytes(p, core.strlen(p))
}

fn sysSetEnv(view str name, view str value) : bool unsafe { c_setenv(name.cstr(), value.cstr(), 1) == 0 }

fn sysUnsetEnv(view str name) : bool unsafe { c_unsetenv(name.cstr()) == 0 }

// sysEnvVars reads environ (the C array of "NAME=value" strings; where it
// is comes from os_linux.bi and os_darwin.bi).
fn sysEnvVars() : List<(str, str)> unsafe {
    var List<(str, str)> out = [];
    let env = environ();
    if mem.isNull(env) { return out; }
    var i = 0;
    while !mem.isNull(env[i]) {
        let p = env[i];
        ref out.push(splitEnv(core.strFromBytes(p, core.strlen(p))));
        i += 1;
    }
    out
}

// sysCurrentDir is getcwd, into a buffer that grows while it is too
// small (ERANGE).
fn sysCurrentDir() : str ! fs.IoError unsafe {
    var cap = 512;
    loop {
        let buf = core.malloc(cap);
        if !mem.isNull(c_getcwd(buf, u64(cap))) {
            let s = core.strFromBytes(buf, core.strlen(buf));
            core.free(buf);
            return s;
        }
        let e = fs.errnoValue();
        if e != 34 {
            let err = fs.ioError(".");
            core.free(buf);
            return err;
        }
        core.free(buf);
        cap *= 2;
    }
}

fn sysSetCurrentDir(view str path) : void ! fs.IoError unsafe {
    if c_chdir(path.cstr()) != 0 { return fs.ioError(path); }
}
