// Other processes (kernel32): open one by id, wait for it, read its exit
// code and image path, end it, and list every process with Toolhelp32.
// Children started with std.os.process are reached by Child.pid().

@link("kernel32") extern c fn OpenProcess(u32 access, i32 inherit, u32 pid) : int;
@link("kernel32") extern c fn TerminateProcess(int h, u32 code) : i32;
@link("kernel32") extern c fn GetExitCodeProcess(int h, *u32 code) : i32;
@link("kernel32") extern c fn WaitForSingleObject(int h, u32 ms) : u32;
@link("kernel32") extern c fn GetCurrentProcessId() : u32;
@link("kernel32") extern c fn GetProcessId(int h) : u32;
@link("kernel32") extern c fn QueryFullProcessImageNameW(int h, u32 flags, *u16 name, *u32 size) : i32;
@link("kernel32") extern c fn CreateToolhelp32Snapshot(u32 flags, u32 pid) : int;
@link("kernel32") extern c fn Process32FirstW(int snap, *u8 entry) : i32;
@link("kernel32") extern c fn Process32NextW(int snap, *u8 entry) : i32;

// Process access rights (winnt.h)
const PROCESS_TERMINATE = 1;
const PROCESS_SET_QUOTA = 256;
const PROCESS_QUERY_LIMITED_INFORMATION = 4096;
const SYNCHRONIZE = 1048576;

const STILL_ACTIVE = 259;
const WAIT_OBJECT_0 = 0;
const WAIT_TIMEOUT = 258;
const INFINITE_WAIT = 4294967295;

// Process is an open handle to a process. Close it with close().
struct Process {
    priv int h;
    priv int id;
}

// openProcess opens process pid with the rights to query, wait for and
// terminate it (access, by default) and returns its handle.
fn openProcess(int pid, int access = PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE | PROCESS_TERMINATE) : Process ! WinError unsafe {
    let h = OpenProcess(u32.wrap(access), 0, u32.wrap(pid));
    if h == 0 { return lastError("OpenProcess {pid}"); }
    Process { h: h, id: pid }
}

// currentPid is this process's id.
fn currentPid() : int unsafe { int(GetCurrentProcessId()) }

// terminatePid ends process pid with an exit code, as taskkill /f does.
fn terminatePid(int pid, int code = 1) : void ! WinError {
    let p = openProcess(pid, PROCESS_TERMINATE)?;
    let r = p.terminate(code);
    p.close();
    r
}

impl Process {
    fn pid(view self) : int { self.id }

    // handle is the process HANDLE, for calls this module does not wrap.
    fn handle(view self) : int { self.h }

    // terminate ends the process at once with an exit code. Ending one
    // that has already exited is not an error.
    fn terminate(view self, int code = 1) : void ! WinError unsafe {
        if TerminateProcess(self.h, u32.wrap(code)) == 0 {
            let e = lastError("TerminateProcess {self.id}");
            if WaitForSingleObject(self.h, 0) != WAIT_OBJECT_0 { return e; }
        }
    }

    // wait waits up to timeoutMs milliseconds (-1: no limit) for the
    // process to end: false on a timeout. Needs SYNCHRONIZE.
    fn wait(view self, int timeoutMs = -1) : bool ! WinError unsafe {
        let ms = timeoutMs < 0 ? u32.wrap(INFINITE_WAIT) : u32.wrap(timeoutMs < 4294967294 ? timeoutMs : 4294967294);
        let r = int(WaitForSingleObject(self.h, ms));
        if r == WAIT_OBJECT_0 { return true; }
        if r == WAIT_TIMEOUT { return false; }
        lastError("WaitForSingleObject {self.id}")
    }

    // exitCode is the process's exit code, or null while it runs.
    fn exitCode(view self) : int? ! WinError unsafe {
        var u32 code = 0;
        if GetExitCodeProcess(self.h, mem.addr(code)) == 0 { return lastError("GetExitCodeProcess {self.id}"); }
        // STILL_ACTIVE is also a code a process can exit with: ask the handle
        if int(code) == STILL_ACTIVE && WaitForSingleObject(self.h, 0) == WAIT_TIMEOUT { return null; }
        int(i32.wrap(int(code)))
    }

    // isRunning reports whether the process has not ended yet.
    fn isRunning(view self) : bool unsafe { WaitForSingleObject(self.h, 0) == WAIT_TIMEOUT }

    // path is the full path of the process's executable.
    fn path(view self) : str ! WinError unsafe {
        var size = 1024;
        loop {
            let buf = mem.alloc<u16>(size);
            var u32 n = u32.wrap(size);
            if QueryFullProcessImageNameW(self.h, 0, buf, mem.addr(n)) != 0 {
                let s = fromWide(buf, int(n));
                mem.free(buf);
                return s;
            }
            let e = lastError("QueryFullProcessImageNameW {self.id}");
            mem.free(buf);
            if e.code != ERROR_INSUFFICIENT_BUFFER || size >= 32768 { return e; }
            size *= 4;
        }
    }

    fn close(view self) unsafe {
        if !noHandle(self.h) { closeHandle(self.h); }
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("Process({self.id})"); }
}

const ERROR_INSUFFICIENT_BUFFER = 122;

// ProcessEntry is one process in a snapshot of the system.
struct ProcessEntry {
    int pid;
    int parentPid;
    int threads;
    str exe;    // the executable's file name, without its directory
}

// listProcesses lists every process running now (Toolhelp32).
fn listProcesses() : List<ProcessEntry> ! WinError unsafe {
    // TH32CS_SNAPPROCESS
    let snap = CreateToolhelp32Snapshot(2, 0);
    if snap == -1 { return lastError("CreateToolhelp32Snapshot"); }
    defer closeHandle(snap);
    // PROCESSENTRY32W: dwSize, cntUsage, th32ProcessID, th32DefaultHeapID
    // (8 bytes at 16), th32ModuleID, cntThreads (28), th32ParentProcessID
    // (32), pcPriClassBase, dwFlags, szExeFile[260] (44); 568 bytes
    var [71]u64 raw;
    let e = mem.cast<u8>(mem.addr(raw));
    memset(e, 0, 568);
    mem.cast<u32>(e)[0] = 568;
    var out = List<ProcessEntry>();
    var ok = Process32FirstW(snap, e);
    while ok != 0 {
        ref out.push(ProcessEntry {
            pid: int(mem.cast<u32>(mem.offset(e, 8))[0]),
            parentPid: int(mem.cast<u32>(mem.offset(e, 32))[0]),
            threads: int(mem.cast<u32>(mem.offset(e, 28))[0]),
            exe: fromWideZ(mem.cast<u16>(mem.offset(e, 44))),
        });
        ok = Process32NextW(snap, e);
    }
    out
}
