// process on Windows: CreateProcessW, anonymous pipes, and threads to read
// and write them at once. Handles are kept as ints (-1 or 0 for none).

@link("kernel32") extern c fn CreateProcessW(*u16 app, *u16 cmd, *u8 pattrs, *u8 tattrs, i32 inherit, u32 flags, *u8 env, *u16 cwd, *u8 si, *u8 pi) : i32;
@link("kernel32") extern c fn CreatePipe(*int r, *int w, *u8 attrs, u32 size) : i32;
@link("kernel32") extern c fn CreateFileW(*u16 name, u32 access, u32 share, *u8 attrs, u32 disposition, u32 flags, int template) : int;
@link("kernel32") extern c fn DuplicateHandle(int srcProc, int h, int dstProc, *int out, u32 access, i32 inherit, u32 options) : i32;
@link("kernel32") extern c fn GetCurrentProcess() : int;
@link("kernel32") extern c fn GetStdHandle(u32 which) : int;
@link("kernel32") @cname("CloseHandle") extern c fn closeHandle(int h) : i32;
@link("kernel32") extern c fn ReadFile(int h, *u8 buf, u32 n, *u32 got, *u8 overlapped) : i32;
@link("kernel32") extern c fn WriteFile(int h, *u8 buf, u32 n, *u32 put, *u8 overlapped) : i32;
@link("kernel32") @cname("WaitForSingleObject") extern c fn waitHandle(int h, u32 ms) : u32;
@link("kernel32") extern c fn GetExitCodeProcess(int h, *u32 code) : i32;
@link("kernel32") extern c fn TerminateProcess(int h, u32 code) : i32;
@link("kernel32") extern c fn GetLastError() : u32;
@link("kernel32") extern c fn GetEnvironmentStringsW() : *u16;
@link("kernel32") extern c fn FreeEnvironmentStringsW(*u16 block) : i32;
@link("kernel32") extern c fn GetFileAttributesW(*u16 name) : u32;
@link("kernel32") extern c fn GetEnvironmentVariableW(*u16 name, *u16 buf, u32 size) : u32;

const FILE_ATTRIBUTE_DIRECTORY = 16;
@link("kernel32") extern c fn MultiByteToWideChar(u32 cp, u32 flags, *u8 src, i32 n, *u16 dst, i32 cap) : i32;
@link("kernel32") extern c fn WideCharToMultiByte(u32 cp, u32 flags, *u16 src, i32 n, *u8 dst, i32 cap, *u8 deflt, *i32 used) : i32;
@link("kernel32") extern c fn InitializeProcThreadAttributeList(*u8 list, u32 count, u32 flags, *u64 size) : i32;
@link("kernel32") extern c fn UpdateProcThreadAttribute(*u8 list, u32 flags, u64 attr, *u8 value, u64 size, *u8 prev, *u64 retSize) : i32;
@link("kernel32") extern c fn DeleteProcThreadAttributeList(*u8 list);
@link("kernel32") extern c fn PeekNamedPipe(int h, *u8 buf, u32 size, *u32 read, *u32 avail, *u32 left) : i32;
@link("kernel32") @cname("Sleep") extern c fn sleepMs(u32 ms);
@link("kernel32") extern c fn GetTickCount64() : u64;

const CP_UTF8 = 65001;
const WAIT_OBJECT_0 = 0;
const INFINITE_MS = 4294967295;
const ERROR_FILE_NOT_FOUND = 2;
const ERROR_PATH_NOT_FOUND = 3;
const ERROR_ACCESS_DENIED = 5;
const ERROR_BROKEN_PIPE = 109;
const ERROR_NO_DATA = 232;
const ERROR_DIRECTORY = 267;
const DUPLICATE_SAME_ACCESS = 2;
const STARTF_USESTDHANDLES = 256;
const CREATE_UNICODE_ENVIRONMENT = 1024;
const EXTENDED_STARTUPINFO_PRESENT = 524288;
const PROC_THREAD_ATTRIBUTE_HANDLE_LIST = 131074;

fn none(int h) : bool { h == 0 || h == -1 }

fn sysClose(int h) unsafe {
    if !none(h) { closeHandle(h); }
}

fn ioLen(int n) : u32 { u32.wrap(n < 1073741824 ? n : 1073741824) }

fn sysRead(int h, *u8 p, int n) : int unsafe {
    var u32 got = 0;
    if ReadFile(h, p, ioLen(n), mem.addr(got), mem.null<u8>()) == 0 {
        // the writer closed its end: the end of the output
        return GetLastError() == ERROR_BROKEN_PIPE ? 0 : -1;
    }
    int(got)
}

fn sysWrite(int h, *u8 p, int n) : int unsafe {
    var u32 put = 0;
    if WriteFile(h, p, ioLen(n), mem.addr(put), mem.null<u8>()) == 0 {
        let e = GetLastError();
        return e == ERROR_BROKEN_PIPE || e == ERROR_NO_DATA ? -2 : -1;
    }
    int(put)
}

// wide converts UTF-8 bytes to UTF-16 with a NUL after them, in a buffer
// the caller frees.
fn wideN(*u8 p, int n) : *u16 unsafe {
    let k = n == 0 ? 0 : int(MultiByteToWideChar(CP_UTF8, 0, p, i32.wrap(n), mem.null<u16>(), 0));
    let w = mem.alloc<u16>(k + 1);
    if k > 0 { MultiByteToWideChar(CP_UTF8, 0, p, i32.wrap(n), w, i32.wrap(k)); }
    w[k] = 0;
    w
}

fn wide(view str s) : *u16 unsafe { wideN(s.cstr(), s.len) }

fn narrow(*u16 w, int n) : str unsafe {
    if n == 0 { return ""; }
    let k = int(WideCharToMultiByte(CP_UTF8, 0, w, i32.wrap(n), mem.null<u8>(), 0, mem.null<u8>(), mem.null<i32>()));
    var b = StrBuf.withCapacity(k);
    let tmp = core.malloc(k + 1);
    WideCharToMultiByte(CP_UTF8, 0, w, i32.wrap(n), tmp, i32.wrap(k), mem.null<u8>(), mem.null<i32>());
    ref b.writeBytes(tmp, k);
    core.free(tmp);
    ref b.take()
}

// quoteArg appends one argument as the C runtime's command-line parser
// (and CommandLineToArgvW) reads it back: quoted when it is empty or has
// spaces, tabs or quotes; inside quotes, backslashes are literal unless
// they come before a quote, where each one is doubled and the quote
// escaped, and the backslashes before the closing quote are doubled.
fn quoteArg(ref StrBuf b, view str a) unsafe {
    var plain = a.len > 0;
    var i = 0;
    while i < a.len && plain {
        let ch = a.byteAt(i);
        if ch == 32 || ch == 9 || ch == 10 || ch == 11 || ch == 34 { plain = false; }
        i += 1;
    }
    if plain {
        ref b.write(a);
        return;
    }
    ref b.writeByte(34);
    var slashes = 0;
    i = 0;
    while i < a.len {
        let ch = a.byteAt(i);
        if ch == 92 {
            slashes += 1;
        } else {
            if ch == 34 {
                ref b.writeRepeat(92, slashes * 2 + 1);
            } else {
                ref b.writeRepeat(92, slashes);
            }
            slashes = 0;
            ref b.writeByte(ch);
        }
        i += 1;
    }
    ref b.writeRepeat(92, slashes * 2);
    ref b.writeByte(34);
}

// commandLine joins argv for CreateProcessW.
fn commandLine(view List<str> argv) : str {
    var b = StrBuf.new();
    var first = true;
    for a in argv {
        if !first { ref b.writeByte(32); }
        first = false;
        unsafe { quoteArg(ref b, a); }
    }
    ref b.take()
}

// envVar is this process's environment variable name, or null.
fn envVar(view str name) : str? unsafe {
    let n = wide(name);
    defer mem.free(n);
    let size = GetEnvironmentVariableW(n, mem.null<u16>(), 0);
    if size == 0 { return null; }
    let buf = mem.alloc<u16>(int(size));
    defer mem.free(buf);
    let got = GetEnvironmentVariableW(n, buf, size);
    if got == 0 || got >= size { return null; }
    narrow(buf, int(got))
}

// isFile reports whether path names a file (not a directory).
fn isFile(view str path) : bool unsafe {
    let w = wide(path);
    defer mem.free(w);
    let a = GetFileAttributesW(w);
    a != u32.wrap(-1) && (a & FILE_ATTRIBUTE_DIRECTORY) == 0
}

// lookPath finds a program named without a path as Go's exec.LookPath
// does on Windows: in the child's PATH (opts.env's, else this process's),
// as name.com, then name.exe, or as given when it already ends in .com or
// .exe. CreateProcess's own search (a null application name) looks in
// this program's folder, the current folder and System32 before PATH,
// and only in this process's PATH, so a CI step whose PATH put Git's bin
// first still got System32's bash.exe, the WSL launcher (#650). null
// leaves the search to CreateProcess: a name with a path, or one no PATH
// entry holds (System32's programs still start when PATH lacks them).
fn lookPath(view str name, view Options opts) : str? unsafe {
    if name.isEmpty() || name.contains("/") || name.contains("\\") || name.contains(":") { return null; }
    var str? search = null;
    if !opts.clearEnv { search = envVar("PATH"); }
    for e in opts.env {
        if e.name.toUpper() == "PATH" { search = e.value; }
    }
    if search == null { return null; }
    let lower = name.toLower();
    var List<str> names = [];
    if lower.endsWith(".exe") || lower.endsWith(".com") {
        ref names.push(name);
    } else {
        ref names.push("{name}.com");
        ref names.push("{name}.exe");
    }
    for entry in search.split(";") {
        var dir = entry.trim();
        if dir.len() >= 2 && dir.startsWith("\"") && dir.endsWith("\"") { dir = dir.sub(1, dir.len() - 1); }
        if dir.isEmpty() { continue; }
        let sep = dir.endsWith("\\") || dir.endsWith("/") ? "" : "\\";
        for n in names {
            let cand = "{dir}{sep}{n}";
            if isFile(cand) { return cand; }
        }
    }
    null
}

fn upperName(view str entry) : str {
    // "=C:=C:\dir" names a drive's directory: its name starts after the first "="
    let eq = entry.find("=", 1) ?? entry.len;
    entry.sub(0, eq).toUpper()
}

// envBlock builds the child's environment block (UTF-16 "NAME=value" NUL
// ... NUL), or null to pass this process's own. Names compare without
// case, as Windows does, and the block is sorted, as CreateProcess wants.
fn envBlock(view Options opts) : *u16 unsafe {
    if !opts.clearEnv && opts.env.len == 0 { return mem.null<u16>(); }
    var List<str> vars = [];
    if !opts.clearEnv {
        let blk = GetEnvironmentStringsW();
        if !mem.isNull(blk) {
            var p = blk;
            while p[0] != 0 {
                var n = 0;
                while p[n] != 0 { n += 1; }
                ref vars.push(narrow(p, n));
                p = mem.offset(p, n + 1);
            }
            FreeEnvironmentStringsW(blk);
        }
    }
    for e in opts.env {
        let key = e.name.toUpper();
        var j = 0;
        while j < vars.len {
            if upperName(vars[j]) == key {
                ref vars.remove(j);
            } else {
                j += 1;
            }
        }
        let v = e.value;
        if v != null { ref vars.push("{e.name}={v}"); }
    }
    ref vars.sortByInPlace((a, b) => upperName(a) < upperName(b));
    var b = StrBuf.new();
    for v in vars {
        ref b.write(v);
        ref b.writeByte(0);
    }
    if vars.len == 0 { ref b.writeByte(0); }
    ref b.writeByte(0);
    let s = ref b.take();
    wideN(s.cstr(), s.len)
}

// SECURITY_ATTRIBUTES: nLength, lpSecurityDescriptor, bInheritHandle
fn inheritable(*u8 sa) unsafe {
    mem.cast<u32>(sa)[0] = 24;
    mem.cast<*u8>(mem.offset(sa, 8))[0] = mem.null<u8>();
    mem.cast<i32>(mem.offset(sa, 16))[0] = 1;
}

// childHandle returns an inheritable handle for the child's stream n (0
// stdin, 1 stdout, 2 stderr), or 0 for none; this side of a pipe goes in
// mine. Only these duplicates are inheritable, and only they are passed.
fn childHandle(Stdio s, int n, ref int mine) : int ! ProcessError unsafe {
    let me = GetCurrentProcess();
    var int out = 0;
    match s {
        inherit => {
            // STD_INPUT_HANDLE -10, STD_OUTPUT_HANDLE -11, STD_ERROR_HANDLE -12
            let h = GetStdHandle(u32.wrap(-10 - n));
            if none(h) { return 0; }
            if DuplicateHandle(me, h, me, mem.addr(out), 0, 1, DUPLICATE_SAME_ACCESS) == 0 { return 0; }
            out
        },
        discard => {
            var [3]int sa;
            inheritable(mem.cast<u8>(mem.addr(sa)));
            let name = wide("NUL");
            defer mem.free(name);
            // GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, OPEN_EXISTING
            let h = CreateFileW(name, u32.wrap(3221225472), 3, mem.cast<u8>(mem.addr(sa)), 3, 0, 0);
            if h == -1 { return ProcessError.Io("NUL: error {GetLastError()}"); }
            h
        },
        pipe => {
            var int r = 0;
            var int w = 0;
            if CreatePipe(mem.addr(r), mem.addr(w), mem.null<u8>(), 0) == 0 {
                return ProcessError.Io("CreatePipe: error {GetLastError()}");
            }
            let child = n == 0 ? r : w;
            mine = n == 0 ? w : r;
            let ok = DuplicateHandle(me, child, me, mem.addr(out), 0, 1, DUPLICATE_SAME_ACCESS);
            closeHandle(child);
            if ok == 0 { return ProcessError.Io("DuplicateHandle: error {GetLastError()}"); }
            out
        },
    }
}

fn sysSpawn(view List<str> argv, view Options opts) : Proc ! ProcessError unsafe {
    var c = Proc {};
    // .bat and .cmd files run through cmd.exe, which parses arguments by
    // other rules: quoting for the C runtime would not protect them
    let prog = argv[0].toLower();
    if prog.endsWith(".bat") || prog.endsWith(".cmd") {
        return ProcessError.InvalidInput("batch files need cmd.exe /c, with cmd's own quoting");
    }
    var [3]int hs;
    hs[0] = 0;
    hs[1] = 0;
    hs[2] = 0;
    let r = spawnWith(argv, opts, ref c, ref hs);
    for h in hs { sysClose(h); }
    if r.isErr() {
        sysClose(c.inH);
        sysClose(c.outH);
        sysClose(c.errH);
        c.inH = -1;
        c.outH = -1;
        c.errH = -1;
    }
    r?;
    c
}

fn spawnWith(view List<str> argv, view Options opts, ref Proc c, ref [3]int hs) : void ! ProcessError unsafe {
    hs[0] = childHandle(opts.stdin, 0, ref c.inH)?;
    hs[1] = childHandle(opts.stdout, 1, ref c.outH)?;
    hs[2] = childHandle(opts.stderr, 2, ref c.errH)?;

    // STARTUPINFOEXW: STARTUPINFOW (104 bytes; dwFlags at 60, the std
    // handles at 80, 88, 96) then the attribute list
    var si = [0; 14];
    let sip = mem.cast<u8>(mem.addr(si));
    mem.cast<u32>(mem.offset(sip, 60))[0] = STARTF_USESTDHANDLES;
    si[10] = hs[0];
    si[11] = hs[1];
    si[12] = hs[2];

    // the handle list: the child inherits these three and nothing else,
    // even while other threads start processes of their own
    var [3]int list;
    var count = 0;
    for h in hs {
        if h != 0 {
            list[count] = h;
            count += 1;
        }
    }
    var u32 flags = CREATE_UNICODE_ENVIRONMENT | u32.wrap(opts.creationFlags);
    if opts.newSession || opts.newProcessGroup { flags = flags | u32.wrap(CREATE_NEW_PROCESS_GROUP); }
    var attrs = mem.null<u8>();
    if count > 0 {
        var u64 size = 0;
        InitializeProcThreadAttributeList(mem.null<u8>(), 1, 0, mem.addr(size));
        attrs = core.malloc(int(size));
        if InitializeProcThreadAttributeList(attrs, 1, 0, mem.addr(size)) == 0 {
            core.free(attrs);
            return ProcessError.Io("InitializeProcThreadAttributeList: error {GetLastError()}");
        }
        UpdateProcThreadAttribute(attrs, 0, u64.wrap(PROC_THREAD_ATTRIBUTE_HANDLE_LIST),
            mem.cast<u8>(mem.addr(list)), u64.wrap(count * 8), mem.null<u8>(), mem.null<u64>());
        flags = flags | EXTENDED_STARTUPINFO_PRESENT;
        mem.cast<u32>(sip)[0] = 112;
        mem.cast<*u8>(mem.offset(sip, 104))[0] = attrs;
    } else {
        mem.cast<u32>(sip)[0] = 104;
    }
    defer {
        if !mem.isNull(attrs) {
            DeleteProcThreadAttributeList(attrs);
            core.free(attrs);
        }
    }

    let cmd = wide(commandLine(argv));
    defer mem.free(cmd);
    let dir = opts.cwd;
    let cwd = dir != null ? wide(dir) : mem.null<u16>();
    defer mem.free(cwd);
    let env = envBlock(opts);
    defer mem.free(env);
    let found = lookPath(argv[0], opts);
    let app = found != null ? wide(found) : mem.null<u16>();
    defer mem.free(app);

    // PROCESS_INFORMATION: hProcess, hThread, dwProcessId, dwThreadId
    var [3]int pi;
    let ok = CreateProcessW(app, cmd, mem.null<u8>(), mem.null<u8>(), count > 0 ? 1 : 0, flags,
        mem.cast<u8>(env), cwd, sip, mem.cast<u8>(mem.addr(pi)));
    if ok == 0 {
        let e = GetLastError();
        if e == ERROR_FILE_NOT_FOUND || e == ERROR_PATH_NOT_FOUND || e == ERROR_DIRECTORY {
            if dir != null && GetFileAttributesW(cwd) == u32.wrap(-1) { return ProcessError.NotFound(dir); }
            return ProcessError.NotFound(argv[0]);
        }
        if e == ERROR_ACCESS_DENIED { return ProcessError.PermissionDenied(argv[0]); }
        return ProcessError.Io("{argv[0]}: CreateProcess error {e}");
    }
    closeHandle(pi[1]);
    c.handle = pi[0];
    c.id = int(mem.cast<u32>(mem.offset(mem.cast<u8>(mem.addr(pi)), 16))[0]);
}

fn sysWait(*Proc c, bool block) : ExitStatus? ! ProcessError unsafe {
    let r = waitHandle(c[0].handle, block ? u32.wrap(INFINITE_MS) : 0);
    if r != WAIT_OBJECT_0 {
        if !block && r == 258 { return null; } // WAIT_TIMEOUT
        return ProcessError.Io("WaitForSingleObject: error {GetLastError()}");
    }
    var u32 code = 0;
    if GetExitCodeProcess(c[0].handle, mem.addr(code)) == 0 {
        return ProcessError.Io("GetExitCodeProcess: error {GetLastError()}");
    }
    // NTSTATUS codes such as 0xC0000005 read as negative, as in C
    ExitStatus { code: int(i32.wrap(int(code))), signal: null }
}

fn sysKill(*Proc c) : void ! ProcessError unsafe {
    if TerminateProcess(c[0].handle, 1) == 0 {
        let e = GetLastError();
        // a process that has ended refuses TerminateProcess
        if waitHandle(c[0].handle, 0) != WAIT_OBJECT_0 { return ProcessError.Io("TerminateProcess: error {e}"); }
    }
}

// Windows has no request to end that every program can take (a console
// program in its own group may get Ctrl+Break, a windowed one WM_CLOSE):
// terminate ends the child as kill does.
fn sysTerminate(*Proc c) : void ! ProcessError unsafe { sysKill(c) }

// sysPoll waits at most ms milliseconds (negative: no limit) for the pipe
// h to have bytes to read or be at its end: 1 when it does, 0 when the
// time ran out, -1 on an error. Anonymous pipes can't be waited on, so it
// peeks, sleeping between looks.
fn sysPoll(int h, int ms) : int unsafe {
    let start = GetTickCount64();
    var pause = 1;
    loop {
        var u32 avail = 0;
        if PeekNamedPipe(h, mem.null<u8>(), 0, mem.null<u32>(), mem.addr(avail), mem.null<u32>()) == 0 {
            // the writer closed its end: a read returns 0 at once
            return GetLastError() == ERROR_BROKEN_PIPE ? 1 : -1;
        }
        if avail > 0 { return 1; }
        let spent = int(GetTickCount64() - start);
        if ms >= 0 && spent >= ms { return 0; }
        var nap = pause;
        if ms >= 0 && ms - spent < nap { nap = ms - spent; }
        sleepMs(u32.wrap(nap));
        if pause < 16 { pause = pause * 2; }
    }
}

fn sysRelease(*Proc c) unsafe {
    sysClose(c[0].handle);
    c[0].handle = 0;
}

// The helpers below run on their own threads (spawn) while the caller
// reads stdout: anonymous pipes have no poll, and blocking reads on
// threads are what Rust's std does here too.

// feedPipe writes data to the child's stdin, a write in flight that
// sysCollect began, and then closes stdin (see closeIn); with feed false
// it does nothing.
fn feedPipe(*Proc c, str data, bool feed) : bool unsafe {
    if !feed { return true; }
    let h = c[0].inH;
    var off = 0;
    while off < data.len {
        let w = sysWrite(h, mem.offset(data.cstr(), off), data.len - off);
        if w <= 0 { break; } // the child stopped reading: the rest is dropped
        off += w;
    }
    endWrite(c);
    closeIn(c);
    true
}

// drainPipe reads h to its end, and closes it; the flag is set when a
// read fails.
fn drainPipe(int h) : (str, bool) unsafe {
    if none(h) { return ("", false); }
    var s = Sink { data: mem.null<u8>(), len: 0, cap: 0 };
    var failed = false;
    loop {
        ref s.reserve(65536);
        let n = sysRead(h, mem.offset(s.data, s.len), s.cap - s.len);
        if n < 0 { failed = true; }
        if n <= 0 { break; }
        s.len += n;
    }
    closeHandle(h);
    if failed {
        ref s.free();
        return ("", true);
    }
    (ref s.take(), false)
}

fn sysCollect(*Proc c, view str input) : (str, str) ! ProcessError unsafe {
    let outH = c[0].outH;
    let errH = c[0].errH;
    c[0].outH = -1;
    c[0].errH = -1;
    // stdin is fed as a write in flight (closed after it, see closeIn)
    var feed = false;
    if beginWrite(c) {
        feed = !none(c[0].inH) && input.len > 0;
        if !feed {
            endWrite(c);
            closeIn(c);
        }
    }
    var out = "";
    var err = "";
    var failed = "";
    if feed || !none(errH) {
        // stdin and stderr on threads of their own, stdout here
        let ft = spawn feedPipe(c, input, feed);
        let et = spawn drainPipe(errH);
        let (o, of) = drainPipe(outH);
        let (e, ef) = await et;
        await ft;
        out = o;
        err = e;
        if of { failed = "stdout"; }
        if ef { failed = "stderr"; }
    } else {
        let (o, of) = drainPipe(outH);
        out = o;
        if of { failed = "stdout"; }
    }
    if failed != "" { return ProcessError.Io("{failed}: read failed"); }
    (out, err)
}
