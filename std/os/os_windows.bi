// os on Windows.

import std.io.fs;

// OS is the operating system the program was built for (see os.bi).
const OS = "windows";

@cname("_getpid") extern c fn crtGetpid() : i32;
@link("kernel32") extern c fn GetComputerNameExA(i32 kind, *u8 buf, *u32 size) : i32;
@cname("_wputenv_s") extern c fn crtWputenvS(*u16 name, *u16 value) : i32;
@link("kernel32") extern c fn GetEnvironmentStringsW() : *u16;
@link("kernel32") extern c fn GetEnvironmentVariableW(*u16 name, *u16 buf, u32 size) : u32;
@link("kernel32") extern c fn SetEnvironmentVariableW(*u16 name, *u16 value) : i32;
@link("kernel32") extern c fn GetLastError() : u32;
@link("kernel32") extern c fn FreeEnvironmentStringsW(*u16 block) : i32;
@link("kernel32") extern c fn GetModuleFileNameW(*u8 module, *u16 buf, u32 size) : u32;
@link("kernel32") extern c fn GetCurrentDirectoryW(u32 size, *u16 buf) : u32;
@link("kernel32") extern c fn SetCurrentDirectoryW(*u16 path) : i32;
@link("kernel32") extern c fn MultiByteToWideChar(u32 cp, u32 flags, *u8 src, i32 n, *u16 dst, i32 cap) : i32;
@link("kernel32") extern c fn WideCharToMultiByte(u32 cp, u32 flags, *u16 src, i32 n, *u8 dst, i32 cap, *u8 deflt, *i32 used) : i32;

fn sysPid() : int { int(crtGetpid()) }

fn sysHostname() : str unsafe {
    var [256]u8 buf;
    let p = mem.cast<u8>(mem.addr(buf));
    var u32 n = 255;
    // ComputerNameDnsHostname, the name gethostname gives elsewhere
    if GetComputerNameExA(1, p, mem.addr(n)) == 0 { return ""; }
    core.strFromBytes(p, int(n))
}

// wideZ converts UTF-8 to UTF-16 with a NUL after it, in a buffer the
// caller frees.
fn wideZ(view str s) : *u16 unsafe {
    let n = s.len;
    let k = n == 0 ? 0 : int(MultiByteToWideChar(65001, 0, s.cstr(), i32.wrap(n), mem.null<u16>(), 0));
    let w = mem.alloc<u16>(k + 1);
    if k > 0 { MultiByteToWideChar(65001, 0, s.cstr(), i32.wrap(n), w, i32.wrap(k)); }
    w[k] = 0;
    w
}

fn narrowN(*u16 w, int n) : str unsafe {
    if n == 0 { return ""; }
    let k = int(WideCharToMultiByte(65001, 0, w, i32.wrap(n), mem.null<u8>(), 0, mem.null<u8>(), mem.null<i32>()));
    let tmp = core.malloc(k + 1);
    WideCharToMultiByte(65001, 0, w, i32.wrap(n), tmp, i32.wrap(k), mem.null<u8>(), mem.null<i32>());
    let s = core.strFromBytes(tmp, k);
    core.free(tmp);
    s
}

// sysEnv reads the process's environment (what setEnv changes and child
// processes get), in UTF-16, so names and values outside the code page
// come through.
fn sysEnv(view str name) : str? unsafe {
    let n = wideZ(name);
    defer mem.free(n);
    var cap = 256;
    loop {
        let buf = mem.alloc<u16>(cap);
        let k = int(GetEnvironmentVariableW(n, buf, u32.wrap(cap)));
        if k == 0 && GetLastError() == 203 {   // ERROR_ENVVAR_NOT_FOUND
            mem.free(buf);
            return null;
        }
        if k < cap {
            let s = narrowN(buf, k);
            mem.free(buf);
            return s;
        }
        mem.free(buf);
        cap = k + 1;
    }
}

// sysSetEnv changes the process's environment and the C runtime's copies
// of it (_wputenv_s does both), so getenv agrees. An empty value is kept
// only in the process's environment: _wputenv_s would remove the variable.
fn sysSetEnv(view str name, view str value) : bool unsafe {
    let n = wideZ(name);
    defer mem.free(n);
    if value.len == 0 {
        let e = wideZ("");
        defer mem.free(e);
        crtWputenvS(n, e);
        return SetEnvironmentVariableW(n, e) != 0;
    }
    let v = wideZ(value);
    defer mem.free(v);
    crtWputenvS(n, v) == 0
}

// sysUnsetEnv removes it from the C runtime's copies and the process's
// environment: a variable set empty is only in the latter, which
// _wputenv_s leaves alone when its own copy has no such name.
fn sysUnsetEnv(view str name) : bool unsafe {
    let n = wideZ(name);
    let v = wideZ("");
    let r = crtWputenvS(n, v);
    SetEnvironmentVariableW(n, mem.null<u16>());
    mem.free(n);
    mem.free(v);
    r == 0
}

// sysEnvVars reads the process's environment block, leaving out the
// "=C:=C:\dir" entries for drives' directories.
fn sysEnvVars() : List<(str, str)> unsafe {
    var List<(str, str)> out = [];
    let blk = GetEnvironmentStringsW();
    if mem.isNull(blk) { return out; }
    var p = blk;
    while p[0] != 0 {
        var n = 0;
        while p[n] != 0 { n += 1; }
        let e = narrowN(p, n);
        if !e.startsWith("=") { ref out.push(splitEnv(e)); }
        p = mem.offset(p, n + 1);
    }
    FreeEnvironmentStringsW(blk);
    out
}

// winIoError is the last Win32 error as fs reports it.
fn winIoError(str what) : fs.IoError unsafe {
    fs.setErrno();
    fs.ioError(what)
}

// sysExePath is GetModuleFileNameW, in UTF-16 so any path comes through,
// into a buffer that grows while the name fills it (a truncated name
// fills it exactly).
fn sysExePath() : str ! fs.IoError unsafe {
    var cap = 260;
    loop {
        let buf = mem.alloc<u16>(cap);
        let n = int(GetModuleFileNameW(mem.null<u8>(), buf, u32.wrap(cap)));
        if n == 0 {
            let e = winIoError("GetModuleFileNameW");
            mem.free(buf);
            return e;
        }
        if n < cap {
            let s = narrowN(buf, n);
            mem.free(buf);
            return s;
        }
        mem.free(buf);
        cap *= 2;
    }
}

// sysCurrentDir is GetCurrentDirectoryW, which tells the size it needs
// (with the NUL) when the buffer is too small.
fn sysCurrentDir() : str ! fs.IoError unsafe {
    var cap = 260;
    loop {
        let buf = mem.alloc<u16>(cap);
        let n = int(GetCurrentDirectoryW(u32.wrap(cap), buf));
        if n == 0 {
            let e = winIoError(".");
            mem.free(buf);
            return e;
        }
        if n < cap {
            let s = narrowN(buf, n);
            mem.free(buf);
            return s;
        }
        mem.free(buf);
        cap = n;
    }
}

fn sysSetCurrentDir(view str path) : void ! fs.IoError unsafe {
    let w = wideZ(path);
    defer mem.free(w);
    if SetCurrentDirectoryW(w) == 0 { return winIoError(path); }
}

@link("kernel32") extern c fn GetCurrentProcess() : *u8;
@link("kernel32") extern c fn K32GetProcessMemoryInfo(*u8 process, *u8 counters, u32 cb) : i32;
@link("kernel32") extern c fn GetProcessHeap() : *u8;
@link("kernel32") extern c fn HeapSummary(*u8 heap, u32 flags, *u8 summary) : i32;

fn sysMemStats() : MemStats unsafe {
    var st = MemStats { resident: -1, peakResident: -1, cHeapInUse: -1, cHeapMapped: -1 };
    // PROCESS_MEMORY_COUNTERS: cb, PageFaultCount (u32 each), then
    // PeakWorkingSetSize, WorkingSetSize, ... (SIZE_T)
    var [10]u64 pmc;
    let p = mem.cast<u8>(mem.addr(pmc));
    mem.cast<u32>(p)[0] = 80;
    if K32GetProcessMemoryInfo(GetCurrentProcess(), p, 80) != 0 {
        st.peakResident = int(pmc[1]);
        st.resident = int(pmc[2]);
    }
    // HEAP_SUMMARY: cb (u32, padded), cbAllocated, cbCommitted,
    // cbReserved, cbMaxReserve (SIZE_T); UCRT's malloc is the process heap
    var [5]u64 hs;
    let h = mem.cast<u8>(mem.addr(hs));
    mem.cast<u32>(h)[0] = 40;
    if HeapSummary(GetProcessHeap(), 0, h) != 0 {
        st.cHeapInUse = int(hs[1]);
        st.cHeapMapped = int(hs[2]);
    }
    st
}
