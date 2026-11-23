// Starting processes with what std.os.process leaves out: as another user
// (CreateProcessAsUserW, from a token), on a given desktop, inside jobs
// from the start, under another parent, inheriting only the handles named,
// through STARTUPINFOEXW and a process-thread attribute list.

@link("kernel32") extern c fn InitializeProcThreadAttributeList(*u8 list, u32 count, u32 flags, *u64 size) : i32;
@link("kernel32") extern c fn UpdateProcThreadAttribute(*u8 list, u32 flags, u64 attr, *u8 value, u64 size, *u8 prev, *u64 retSize) : i32;
@link("kernel32") extern c fn DeleteProcThreadAttributeList(*u8 list);
@link("kernel32") extern c fn CreateProcessW(*u16 app, *u16 cmd, *u8 pattrs, *u8 tattrs, i32 inherit, u32 flags, *u8 env, *u16 cwd, *StartupInfoEx si, *ProcessInformation pi) : i32;
@link("advapi32") extern c fn CreateProcessAsUserW(int token, *u16 app, *u16 cmd, *u8 pattrs, *u8 tattrs, i32 inherit, u32 flags, *u8 env, *u16 cwd, *StartupInfoEx si, *ProcessInformation pi) : i32;
@link("kernel32") extern c fn ResumeThread(int h) : u32;
@link("kernel32") extern c fn SetHandleInformation(int h, u32 mask, u32 flags) : i32;

// Process creation flags (winbase.h)
const DEBUG_PROCESS = 1;
const CREATE_SUSPENDED = 4;
const DETACHED_PROCESS = 8;
const CREATE_NEW_CONSOLE = 16;
const CREATE_NEW_PROCESS_GROUP = 512;
const CREATE_UNICODE_ENVIRONMENT = 1024;
const EXTENDED_STARTUPINFO_PRESENT = 524288;
const CREATE_BREAKAWAY_FROM_JOB = 16777216;
const CREATE_DEFAULT_ERROR_MODE = 67108864;
const CREATE_NO_WINDOW = 134217728;
const BELOW_NORMAL_PRIORITY_CLASS = 16384;
const IDLE_PRIORITY_CLASS = 64;
const HIGH_PRIORITY_CLASS = 128;

// PROC_THREAD_ATTRIBUTE_* (winbase.h)
const PROC_THREAD_ATTRIBUTE_PARENT_PROCESS = 131072;    // 0x20000
const PROC_THREAD_ATTRIBUTE_HANDLE_LIST = 131074;       // 0x20002
const PROC_THREAD_ATTRIBUTE_JOB_LIST = 131085;          // 0x2000D

const STARTF_USESHOWWINDOW = 1;
const STARTF_USESTDHANDLES = 256;
const HANDLE_FLAG_INHERIT = 1;

// STARTUPINFOEXW (processthreadsapi.h, winbase.h): STARTUPINFOW (104
// bytes on x64) and the attribute list.
struct StartupInfoEx {
    u32 cb = 112;
    *u8 reserved = mem.null<u8>();
    *u16 desktop = mem.null<u16>();
    *u16 title = mem.null<u16>();
    u32 x = 0;
    u32 y = 0;
    u32 xSize = 0;
    u32 ySize = 0;
    u32 xCountChars = 0;
    u32 yCountChars = 0;
    u32 fillAttribute = 0;
    u32 flags = 0;
    u16 showWindow = 0;
    u16 cbReserved2 = 0;
    *u8 reserved2 = mem.null<u8>();
    int stdInput = 0;
    int stdOutput = 0;
    int stdError = 0;
    *u8 attributeList = mem.null<u8>();
}

comptime assert sizeof(StartupInfoEx) == 112;
comptime assert offsetof(StartupInfoEx, flags) == 60;
comptime assert offsetof(StartupInfoEx, stdInput) == 80;
comptime assert offsetof(StartupInfoEx, attributeList) == 104;

// PROCESS_INFORMATION
struct ProcessInformation {
    int process = 0;
    int thread = 0;
    u32 pid = 0;
    u32 tid = 0;
}

comptime assert sizeof(ProcessInformation) == 24;

// StartOptions: how startProcess and startAsUser start a process. Handles
// are HANDLE values (Job.handle(), Process.handle(), a pipe end's).
struct StartOptions {
    str       cwd       = "";       // working directory; "": the caller's
    List<str>? env      = null;     // NAME=value entries; null: the caller's, or for startAsUser the user's own (Token.environment)
    str       desktop   = "";       // window station and desktop; startAsUser's "" is winsta0\default, the interactive one
    int       flags     = 0;        // more creation flags: CREATE_NO_WINDOW, CREATE_SUSPENDED, CREATE_BREAKAWAY_FROM_JOB, CREATE_NEW_CONSOLE, ...
    int       parent    = 0;        // a process (PROCESS_CREATE_PROCESS access) to be the parent instead of this one
    List<int> jobs      = [];       // jobs it is in from its first instruction (Windows 10 and later)
    List<int> inherit   = [];       // the only handles it inherits; each must be inheritable (makeInheritable)
    int       stdIn     = 0;        // standard handles; any set means all three are used (and inherited)
    int       stdOut    = 0;
    int       stdErr    = 0;
    int       show      = -1;       // SW_* for its first window; -1 leaves it to the program
}

// Started is a process just started: its handle, and its main thread's
// id and (while CREATE_SUSPENDED, until resumeThread) handle.
struct Started {
    Process process;
    int tid;
    int thread;     // 0 unless CREATE_SUSPENDED was asked for
}

// startProcess runs a command line (std.os.process.commandLine(argv)
// quotes one) as this process's user.
fn startProcess(view str commandLine, view StartOptions o) : Started ! WinError { unsafe { createProcess(0, commandLine, o) } }

// startAsUser runs a command line as a token's user
// (CreateProcessAsUserW): a primary token, from sessionUserToken or
// Token.duplicate. Starting a process in another session or for another
// user needs a service's rights (SeAssignPrimaryTokenPrivilege,
// SeIncreaseQuotaPrivilege); a token of this process's own user does not.
fn startAsUser(view Token t, view str commandLine, view StartOptions o) : Started ! WinError { unsafe { createProcess(t.handle(), commandLine, o) } }

// resumeThread starts a suspended thread (Started.thread) and closes its
// handle.
fn resumeThread(int thread) : void ! WinError unsafe {
    let r = ResumeThread(thread);
    let e = lastError("ResumeThread");
    closeHandle(thread);
    if r == 4294967295 { return e; }
}

// makeInheritable marks a handle as one child processes may inherit (or
// not), for StartOptions.inherit and the std handles.
fn makeInheritable(int h, bool on = true) : void ! WinError unsafe {
    if SetHandleInformation(h, u32(HANDLE_FLAG_INHERIT), on ? u32(HANDLE_FLAG_INHERIT) : u32(0)) == 0 { return lastError("SetHandleInformation"); }
}

unsafe fn createProcess(int token, view str commandLine, view StartOptions o) : Started ! WinError {
    // the handles to inherit: those named, and the std handles
    var List<int> handles = o.inherit.clone();
    let useStd = o.stdIn != 0 || o.stdOut != 0 || o.stdErr != 0;
    if useStd {
        for h in [o.stdIn, o.stdOut, o.stdErr] {
            if h != 0 && !handles.contains(h) { ref handles.push(h); }
        }
    }
    var count = 0;
    if o.parent != 0 { count += 1; }
    if !o.jobs.isEmpty() { count += 1; }
    if !handles.isEmpty() { count += 1; }
    // the attribute list, and the values it points at (which must outlive
    // the call)
    var u64 size = 0;
    var attrs = mem.null<u8>();
    var parent = o.parent;
    let jobs = mem.allocZeroed<int>(max(o.jobs.len(), 1));
    for i, j in o.jobs { jobs[i] = j; }
    let hs = mem.allocZeroed<int>(max(handles.len(), 1));
    for i, h in handles { hs[i] = h; }
    defer {
        if !mem.isNull(attrs) {
            DeleteProcThreadAttributeList(attrs);
            mem.free(attrs);
        }
        mem.free(jobs);
        mem.free(hs);
    }
    if count > 0 {
        InitializeProcThreadAttributeList(mem.null<u8>(), u32.wrap(count), 0, mem.addr(size));
        let list = mem.allocZeroed<u8>(max(int(size), 1));
        if InitializeProcThreadAttributeList(list, u32.wrap(count), 0, mem.addr(size)) == 0 {
            let e = lastError("InitializeProcThreadAttributeList");
            mem.free(list);
            return e;
        }
        attrs = list;
        if o.parent != 0 && UpdateProcThreadAttribute(attrs, 0, u64(PROC_THREAD_ATTRIBUTE_PARENT_PROCESS), mem.cast<u8>(mem.addr(parent)), 8, mem.null<u8>(), mem.null<u64>()) == 0 {
            return lastError("UpdateProcThreadAttribute parent");
        }
        if !o.jobs.isEmpty() && UpdateProcThreadAttribute(attrs, 0, u64(PROC_THREAD_ATTRIBUTE_JOB_LIST), mem.cast<u8>(jobs), u64(o.jobs.len() * 8), mem.null<u8>(), mem.null<u64>()) == 0 {
            return lastError("UpdateProcThreadAttribute jobs");
        }
        if !handles.isEmpty() && UpdateProcThreadAttribute(attrs, 0, u64(PROC_THREAD_ATTRIBUTE_HANDLE_LIST), mem.cast<u8>(hs), u64(handles.len() * 8), mem.null<u8>(), mem.null<u64>()) == 0 {
            return lastError("UpdateProcThreadAttribute handles");
        }
    }
    var desk = o.desktop;
    if desk.isEmpty() && token != 0 { desk = "winsta0\\default"; }
    let wdesk = wide(desk);
    var si = StartupInfoEx { attributeList: attrs };
    if !desk.isEmpty() { si.desktop = wdesk.asSlice().data(); }
    if useStd {
        si.flags = si.flags | u32(STARTF_USESTDHANDLES);
        si.stdInput = o.stdIn;
        si.stdOutput = o.stdOut;
        si.stdError = o.stdErr;
    }
    if o.show >= 0 {
        si.flags = si.flags | u32(STARTF_USESHOWWINDOW);
        si.showWindow = u16.wrap(o.show);
    }
    // the environment: the one given, or the user's own for another user
    var List<u16> envW = [];
    var userEnv = mem.null<u8>();
    var envP = mem.null<u8>();
    let env = o.env;
    if env != null {
        for kv in env {
            ref envW.append(toUtf16(kv));
            ref envW.push(0);
        }
        if envW.isEmpty() { ref envW.push(0); }
        ref envW.push(0);
        envP = mem.cast<u8>(envW.asSlice().data());
    } else if token != 0 {
        if CreateEnvironmentBlock(mem.addr(userEnv), token, 0) == 0 { return lastError("CreateEnvironmentBlock"); }
        envP = userEnv;
    }
    defer {
        if !mem.isNull(userEnv) { DestroyEnvironmentBlock(userEnv); }
    }
    var flags = o.flags | CREATE_UNICODE_ENVIRONMENT;
    if count > 0 { flags = flags | EXTENDED_STARTUPINFO_PRESENT; } else { si.cb = 104; }
    var cmd = wide(commandLine);
    let wcwd = wide(o.cwd);
    let cwdP = o.cwd.isEmpty() ? mem.null<u16>() : wcwd.asSlice().data();
    let i32 inherit = handles.isEmpty() ? 0 : 1;
    var pi = ProcessInformation {};
    let ok = token == 0
        ? CreateProcessW(mem.null<u16>(), cmd.asMutSlice().data(), mem.null<u8>(), mem.null<u8>(), inherit, u32.wrap(flags), envP, cwdP, mem.addr(si), mem.addr(pi))
        : CreateProcessAsUserW(token, mem.null<u16>(), cmd.asMutSlice().data(), mem.null<u8>(), mem.null<u8>(), inherit, u32.wrap(flags), envP, cwdP, mem.addr(si), mem.addr(pi));
    if ok == 0 { return lastError(token == 0 ? "CreateProcessW" : "CreateProcessAsUserW"); }
    var thread = pi.thread;
    if (o.flags & CREATE_SUSPENDED) == 0 {
        closeHandle(pi.thread);
        thread = 0;
    }
    Started { process: Process { h: pi.process, id: int(pi.pid) }, tid: int(pi.tid), thread: thread }
}
