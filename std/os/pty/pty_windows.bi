// pty on Windows: a ConPTY pseudoconsole (CreatePseudoConsole, Windows 10
// 1809 and later, looked up at run time) between two anonymous pipes, and
// the child started on it through STARTUPINFOEX with
// PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE. The output pipe stays open while
// the pseudoconsole lives, even after its programs have ended, so a thread
// pool wait closes the pseudoconsole when the child ends: the reader then
// gets the last of the output and the end. Pipes have no poll: a read or
// write in a task hands its thread over first (blocking), as process does.

import std.os.process;

@link("kernel32") @cname("GetModuleHandleA") extern c fn ptyModule(*u8 name) : *u8;
@link("kernel32") @cname("GetProcAddress") extern c fn ptyProcAddress(*u8 module, *u8 name) : *u8;
@link("kernel32") @cname("RegisterWaitForSingleObject") extern c fn ptyRegisterWait(**u8 wait, *u8 h, *u8 callback, *u8 ctx, u32 ms, u32 flags) : i32;
@link("kernel32") @cname("UnregisterWaitEx") extern c fn ptyUnregisterWait(*u8 wait, *u8 done) : i32;

type CreatePseudoConsoleFn = extern c fn(u32, int, int, u32, *int) : i32;
type ResizePseudoConsoleFn = extern c fn(int, u32) : i32;
type ClosePseudoConsoleFn = extern c fn(int) : i32;

const PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE = 131094;    // 0x20016
const WT_EXECUTEONLYONCE = 8;
const WT_EXECUTELONGFUNCTION = 16;

// conptyFns holds CreatePseudoConsole, ResizePseudoConsole and
// ClosePseudoConsole, 0 where kernel32 has none; [3] is set once looked up.
fn conptyFns() : *int unsafe {
    let st = mem.cast<int>(core.static<[4]int>("pty.fns"));
    if st[3] == 0 {
        let k = ptyModule("kernel32.dll".cstr());
        if !mem.isNull(k) {
            st[0] = core.bitcast<int>(ptyProcAddress(k, "CreatePseudoConsole".cstr()));
            st[1] = core.bitcast<int>(ptyProcAddress(k, "ResizePseudoConsole".cstr()));
            st[2] = core.bitcast<int>(ptyProcAddress(k, "ClosePseudoConsole".cstr()));
        }
        st[3] = 1;
    }
    st
}

// coord is a COORD passed by value: X (columns) low, Y (rows) high.
fn coord(int cols, int rows) : u32 { u32.wrap((cols & 65535) | ((rows & 65535) << 16)) }

fn sysSpawn(*Term t, view List<str> argv, view Options opts, view process.Options po) : void ! PtyError unsafe {
    let fns = conptyFns();
    if fns[0] == 0 || fns[1] == 0 || fns[2] == 0 {
        return PtyError.Unsupported("ConPTY needs Windows 10 1809 or later");
    }
    let prog = argv[0].toLower();
    if prog.endsWith(".bat") || prog.endsWith(".cmd") {
        return PtyError.InvalidInput("batch files need cmd.exe /c, with cmd's own quoting");
    }
    // input: the pseudoconsole reads inR, this side writes inW; output: it
    // writes outW, this side reads outR
    var int inR = 0;
    var int inW = 0;
    var int outR = 0;
    var int outW = 0;
    if process.CreatePipe(mem.addr(inR), mem.addr(inW), mem.null<u8>(), 0) == 0 {
        return PtyError.Io("CreatePipe: error {process.GetLastError()}");
    }
    if process.CreatePipe(mem.addr(outR), mem.addr(outW), mem.null<u8>(), 0) == 0 {
        let e = process.GetLastError();
        process.closeHandle(inR);
        process.closeHandle(inW);
        return PtyError.Io("CreatePipe: error {e}");
    }
    var int hpc = 0;
    let hr = core.bitcast<CreatePseudoConsoleFn>(fns[0])(coord(t[0].cols, t[0].rows), inR, outW, 0, mem.addr(hpc));
    // the pseudoconsole holds duplicates of its ends
    process.closeHandle(inR);
    process.closeHandle(outW);
    if hr != 0 {
        process.closeHandle(inW);
        process.closeHandle(outR);
        return PtyError.Io("CreatePseudoConsole: HRESULT {u32.wrap(int(hr)):x}");
    }
    t[0].fd = outR;
    t[0].inH = inW;
    t[0].hpc = hpc;
    let r = startChild(t, argv, opts, po);
    if r.isErr() {
        // no program is attached, so closing it does not wait on output
        process.closeHandle(outR);
        process.closeHandle(inW);
        closeConsole(t);
        t[0].fd = -1;
        t[0].inH = -1;
        return r;
    }
    // close the pseudoconsole when the child ends, on a thread pool thread
    // (it may wait for the output to be read)
    var wh = mem.null<u8>();
    if ptyRegisterWait(mem.addr(wh), core.bitsPtr(t[0].handle), core.fnAddr(bicPtyChildEnded), mem.cast<u8>(t), u32.wrap(process.INFINITE_MS),
        WT_EXECUTEONLYONCE | WT_EXECUTELONGFUNCTION) != 0 {
        t[0].waiter = core.ptrBits(wh);
    }
}

fn startChild(*Term t, view List<str> argv, view Options opts, view process.Options po) : void ! PtyError unsafe {
    var u64 size = 0;
    process.InitializeProcThreadAttributeList(mem.null<u8>(), 1, 0, mem.addr(size));
    let attrs = core.malloc(int(size));
    if process.InitializeProcThreadAttributeList(attrs, 1, 0, mem.addr(size)) == 0 {
        core.free(attrs);
        return PtyError.Io("InitializeProcThreadAttributeList: error {process.GetLastError()}");
    }
    defer {
        process.DeleteProcThreadAttributeList(attrs);
        core.free(attrs);
    }
    // the attribute's value is the HPCON itself
    if process.UpdateProcThreadAttribute(attrs, 0, u64.wrap(PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE), core.bitsPtr(t[0].hpc), 8,
        mem.null<u8>(), mem.null<u64>()) == 0 {
        return PtyError.Io("UpdateProcThreadAttribute: error {process.GetLastError()}");
    }
    // STARTUPINFOEXW: cb 112, dwFlags at 60, the std handles at 80, 88 and
    // 96, the attribute list at 104. The std handles are set invalid, or a
    // child of a process whose own are redirected would write to those
    // rather than to the pseudoconsole.
    var si = [0; 14];
    let sip = mem.cast<u8>(mem.addr(si));
    mem.cast<u32>(sip)[0] = 112;
    mem.cast<u32>(mem.offset(sip, 60))[0] = process.STARTF_USESTDHANDLES;
    si[10] = -1;
    si[11] = -1;
    si[12] = -1;
    mem.cast<*u8>(mem.offset(sip, 104))[0] = attrs;

    let cmd = process.wide(process.commandLine(argv));
    defer mem.free(cmd);
    let dir = opts.cwd;
    let cwd = dir != null ? process.wide(dir) : mem.null<u16>();
    defer mem.free(cwd);
    let env = process.envBlock(po);
    defer mem.free(env);
    let found = process.lookPath(argv[0], po);
    let app = found != null ? process.wide(found) : mem.null<u16>();
    defer mem.free(app);

    // PROCESS_INFORMATION: hProcess, hThread, dwProcessId, dwThreadId
    var [3]int pi;
    let flags = u32(process.EXTENDED_STARTUPINFO_PRESENT | process.CREATE_UNICODE_ENVIRONMENT);
    let ok = process.CreateProcessW(app, cmd, mem.null<u8>(), mem.null<u8>(), 0, flags, mem.cast<u8>(env), cwd, sip,
        mem.cast<u8>(mem.addr(pi)));
    if ok == 0 {
        let e = process.GetLastError();
        if e == process.ERROR_FILE_NOT_FOUND || e == process.ERROR_PATH_NOT_FOUND || e == process.ERROR_DIRECTORY {
            if dir != null && process.GetFileAttributesW(cwd) == u32.wrap(-1) { return PtyError.NotFound(dir); }
            return PtyError.NotFound(argv[0]);
        }
        if e == process.ERROR_ACCESS_DENIED { return PtyError.PermissionDenied(argv[0]); }
        return PtyError.Io("{argv[0]}: CreateProcess error {e}");
    }
    process.closeHandle(pi[1]);
    t[0].handle = pi[0];
    t[0].pid = int(mem.cast<u32>(mem.offset(mem.cast<u8>(mem.addr(pi)), 16))[0]);
}

// bicPtyChildEnded runs on a thread pool thread when the child ends.
export c fn bicPtyChildEnded(*u8 ctx, u8 timedOut) unsafe { closeConsole(mem.cast<Term>(ctx)); }

// closeConsole closes the pseudoconsole, once: the programs still attached
// to it end, and the output pipe reaches its end once read.
fn closeConsole(*Term t) unsafe {
    core.spinLock(mem.addr(t[0].lock));
    let h = t[0].hpc;
    t[0].hpc = 0;
    core.spinUnlock(mem.addr(t[0].lock));
    if h != 0 { core.bitcast<ClosePseudoConsoleFn>(conptyFns()[2])(h); }
}

fn sysResize(*Term t, int cols, int rows) : void ! PtyError unsafe {
    core.spinLock(mem.addr(t[0].lock));
    let h = t[0].hpc;
    var hr = 0;
    if h != 0 { hr = int(core.bitcast<ResizePseudoConsoleFn>(conptyFns()[1])(h, coord(cols, rows))); }
    core.spinUnlock(mem.addr(t[0].lock));
    if h == 0 { return PtyError.Closed; }
    if hr != 0 { return PtyError.Io("ResizePseudoConsole: HRESULT {u32.wrap(hr):x}"); }
}

fn sysRead(*Term t, ref List<u8> buf, int max) : int ! PtyError unsafe {
    if max <= 0 { return 0; }
    let want = max < 65536 ? max : 65536;
    ref buf.reserve(want);
    let d = buf.asSlice().data();
    let at = mem.offset(d, buf.len());
    let h = t[0].fd;
    // the end of the output reads as a broken pipe: 0
    let n = blocking(() => process.sysRead(h, at, want));
    if n < 0 { return PtyError.Io("read: error {process.GetLastError()}"); }
    if n == 0 { return 0; }
    mem.write(mem.addr(buf), 0, List<u8>.fromRaw(d, buf.len() + n, buf.capacity()));
    n
}

fn sysWrite(*Term t, *u8 p, int n) : void ! PtyError unsafe {
    let h = t[0].inH;
    var off = 0;
    while off < n {
        let at = mem.offset(p, off);
        let left = n - off;
        let w = blocking(() => process.sysWrite(h, at, left));
        if w == -2 { return PtyError.Closed; }
        if w < 0 { return PtyError.Io("write: error {process.GetLastError()}"); }
        off += w;
    }
}

fn sysKill(*Term t) : void ! PtyError unsafe {
    if process.TerminateProcess(t[0].handle, 1) == 0 {
        let e = process.GetLastError();
        // a process that has ended refuses TerminateProcess
        if process.waitHandle(t[0].handle, 0) != process.WAIT_OBJECT_0 { return PtyError.Io("TerminateProcess: error {e}"); }
    }
}

fn sysWait(*Term t, bool block) : process.ExitStatus? ! PtyError unsafe {
    let h = t[0].handle;
    let r = block ? blocking(() => process.waitHandle(h, u32.wrap(process.INFINITE_MS))) : process.waitHandle(h, 0);
    if r != process.WAIT_OBJECT_0 {
        if !block && r == 258 { return null; } // WAIT_TIMEOUT
        return PtyError.Io("WaitForSingleObject: error {process.GetLastError()}");
    }
    var u32 code = 0;
    if process.GetExitCodeProcess(h, mem.addr(code)) == 0 {
        return PtyError.Io("GetExitCodeProcess: error {process.GetLastError()}");
    }
    process.ExitStatus { code: int(i32.wrap(int(code))), signal: null }
}

// sysWake ends the calls in progress: closing the pseudoconsole ends its
// programs and so the output, which a read in progress drains (that is
// what ClosePseudoConsole may wait for).
fn sysWake(*Term t) unsafe { blocking(() => closeConsole(t)); }

// sysFinish closes this side's pipe ends, then the pseudoconsole: with
// nobody left to read, ClosePseudoConsole must not wait for a reader.
fn sysFinish(*Term t) unsafe {
    process.sysClose(t[0].fd);
    process.sysClose(t[0].inH);
    t[0].fd = -1;
    t[0].inH = -1;
    closeConsole(t);
}

// sysRelease stops the thread pool wait (waiting for a callback in
// progress, which may close the pseudoconsole) and closes the process.
fn sysRelease(*Term t) unsafe {
    if t[0].waiter != 0 {
        ptyUnregisterWait(core.bitsPtr(t[0].waiter), core.bitsPtr(-1));
        t[0].waiter = 0;
    }
    process.sysClose(t[0].handle);
    t[0].handle = 0;
}
