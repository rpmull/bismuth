// process: run other programs.
//
//   let r = process.run(["git", "status"])?;
//   print("exit {r.status}: {r.stdout}");
//
//   let c = process.start(["sort"], { stdin: .pipe, stdout: .pipe })?;
//   c.writeStdin("b\na\n")?;
//   c.closeStdin();
//   let sorted = c.readStdoutText()?;
//   let status = c.wait()?;
//
// A Child can be shared between tasks (clone): one may write stdin while
// another reads stdout (pollStdout waits for it with a timeout) and a
// third waits for the child to end.
//
// Arguments are a list and reach the program as they are: there is no
// shell. Starting a process, its pipes and waiting are per OS:
// process_unix.bi (posix_spawn), process_linux.bi, process_darwin.bi and
// process_windows.bi (CreateProcessW).

// Stdio says what one of the child's standard streams is connected to.
enum Stdio {
    inherit,    // this process's own stream
    pipe,       // a pipe this process writes (stdin) or reads (stdout, stderr)
    discard,    // the null device: no input, output thrown away
}

enum ProcessError {
    NotFound(str path),         // the program, or the working directory
    PermissionDenied(str path),
    InvalidInput(str reason),   // an empty argument list, a NUL byte, a bad variable name
    NotPiped(str stream),       // reading or writing a stream that is not .pipe
    Io(str message),
}

// EnvVar is one change to the child's environment: value null removes it.
struct EnvVar {
    str  name;
    str? value;
}

// Windows process creation flags for Options.creationFlags.
const CREATE_NEW_CONSOLE = 16;          // a console window of its own
const CREATE_NEW_PROCESS_GROUP = 512;   // Ctrl+C in this console does not reach it
const CREATE_NO_WINDOW = 134217728;     // a console program without a console window
const DETACHED_PROCESS = 8;             // no console at all

// Options for start and run. Every field has a default: the child inherits
// this process's streams, working directory and environment, and stays in
// this process's session and process group.
struct Options {
    Stdio        stdin    = .inherit;
    Stdio        stdout   = .inherit;
    Stdio        stderr   = .inherit;
    str?         cwd      = null;
    bool         clearEnv = false;   // start from an empty environment
    List<EnvVar> env      = [];      // applied in order, after clearEnv
    // Windows: CreateProcess flags added to the ones start uses, such as
    // CREATE_NO_WINDOW for a service's or a tray program's child, so it
    // opens no console window. Ignored on Linux and macOS.
    int          creationFlags = 0;
    // newSession starts the child in a session of its own (setsid), with no
    // controlling terminal, so a terminal's hangup or Ctrl+C never reaches
    // it; newProcessGroup only in a process group of its own (setpgid). On
    // Windows either starts it in a new process group
    // (CREATE_NEW_PROCESS_GROUP).
    bool         newSession      = false;
    bool         newProcessGroup = false;
    // passFds are descriptors of this process (a socket's rawFd, a pipe's)
    // that the child gets at the same numbers, to take over (std.net's
    // streamFromFd and listenerFromFd); no other descriptor past 2 reaches
    // it. Linux, macOS and OSMX; ignored on Windows.
    List<int>    passFds         = [];

    fn setEnv(ref self, str name, str value) { ref self.env.push(EnvVar { name: name, value: value }); }
    fn removeEnv(ref self, str name) { ref self.env.push(EnvVar { name: name, value: null }); }
}

// ExitStatus is how a process ended: an exit code, or on Linux and macOS
// the signal that killed it.
struct ExitStatus {
    int? code;
    int? signal;

    fn success(view self) : bool { (self.code ?? -1) == 0 }

    fn format(view self, ref StrBuf b, str spec) {
        if self.signal != null {
            ref b.write("signal {self.signal}");
        } else {
            ref b.write("exit code {self.code ?? -1}");
        }
    }
}

// Output is what run and Child.output collect.
struct Output {
    ExitStatus status;
    str        stdout;
    str        stderr;
}

// Child is a running (or finished) process. Copies share it; when the last
// one goes away its pipes are closed, but it is not waited for or killed.
struct Child {
    priv *Proc b;
}

// Proc is the state behind a Child.
struct Proc {
    int rc     = 1;
    int id     = 0;
    int handle = 0;             // the process handle on Windows, 0 elsewhere
    int inH    = -1;            // this side of each pipe; -1 when not piped or closed
    int outH   = -1;
    int errH   = -1;
    int inState = 0;            // writes to stdin in flight, and IN_CLOSING, IN_CLOSED
    int outState = 0;           // reads of stdout in flight, and the same flags
    int errState = 0;           // reads of stderr in flight, and the same flags
    ExitStatus? status = null;
}

// Closing a pipe waits for the reads or writes in flight on it: closePipe
// sets IN_CLOSING, and whoever finds none left in flight (closePipe, or
// the last reader or writer) closes it, once (IN_CLOSED), so a read or
// write never meets a closed handle or one whose number the OS has given
// to another file.
const IN_CLOSING = 1099511627776;   // 1 << 40
const IN_CLOSED = 2199023255552;    // 1 << 41

// start runs argv[0] with the arguments after it. A program name without
// a path separator is looked up in PATH.
fn start(view List<str> argv, view Options opts = {}) : Child ! ProcessError unsafe {
    checkInput(argv, opts)?;
    if opts.stdout == .inherit || opts.stderr == .inherit { core.flushStdout(); }
    let p = sysSpawn(argv, opts)?;
    let b = mem.alloc<Proc>(1);
    mem.write(b, 0, p);
    Child { b: b }
}

// run starts a program, waits for it, and returns its exit status and
// everything it wrote to stdout and stderr. stdin is as opts says (.pipe
// gives it empty input); opts.stdout and opts.stderr are ignored.
fn run(view List<str> argv, view Options opts = {}) : Output ! ProcessError {
    var o = opts;
    o.stdout = .pipe;
    o.stderr = .pipe;
    let c = start(argv, o)?;
    c.output()
}

fn checkInput(view List<str> argv, view Options opts) : void ! ProcessError {
    if argv.len == 0 { return ProcessError.InvalidInput("no program to run"); }
    for a in argv {
        if hasNul(a) { return ProcessError.InvalidInput("NUL byte in argument"); }
    }
    for e in opts.env {
        // Windows keeps per-drive directories in names starting with "="
        if e.name.isEmpty() || e.name.find("=", 1) != null || hasNul(e.name) {
            return ProcessError.InvalidInput("bad environment variable name \"{e.name}\"");
        }
        let v = e.value;
        if v != null && hasNul(v) { return ProcessError.InvalidInput("NUL byte in {e.name}"); }
    }
    let cwd = opts.cwd;
    if cwd != null && hasNul(cwd) { return ProcessError.InvalidInput("NUL byte in cwd"); }
}

fn hasNul(view str s) : bool unsafe { core.strlen(s.cstr()) != s.len }

impl Child {
    // pid is the process id.
    fn pid(view self) : int unsafe { self.b[0].id }

    // writeStdin writes all of data to the child's stdin. Once stdin is
    // closed (closeStdin, wait) it fails with NotPiped.
    fn writeStdin(view self, view str data) : void ! ProcessError unsafe {
        writeIn(self.b, data.cstr(), data.len)
    }

    fn writeStdinBytes(view self, view List<u8> data) : void ! ProcessError unsafe {
        writeIn(self.b, mem.cast<u8>(data.asSlice().data()), data.len)
    }

    // closeStdin closes the child's stdin, so it reads the end of its input:
    // at once, or when a write another task has in flight ends.
    fn closeStdin(view self) unsafe { closeIn(self.b); }

    // closeStdout closes this side of the child's stdout pipe without
    // ending the child: what it writes there from then on fails (EPIPE,
    // or SIGPIPE unless it ignores that, on Linux and macOS;
    // ERROR_NO_DATA on Windows), which ends most programs that only write
    // output, as a pipe's reader going away does. A read another task has
    // in flight finishes first, and the pipe closes when it returns.
    // Reading stdout afterwards fails with NotPiped.
    fn closeStdout(view self) unsafe {
        closePipe(mem.addr(self.b[0].outState), mem.addr(self.b[0].outH));
    }

    // closeStderr is closeStdout for stderr.
    fn closeStderr(view self) unsafe {
        closePipe(mem.addr(self.b[0].errState), mem.addr(self.b[0].errH));
    }

    // readStdout appends at most max bytes to buf, waiting until some
    // arrive, and returns how many: 0 at the end of the output.
    fn readStdout(view self, ref List<u8> buf, int max = 65536) : int ! ProcessError unsafe {
        let b = self.b;
        if !beginUse(mem.addr(b[0].outState), mem.addr(b[0].outH)) { return ProcessError.NotPiped("stdout"); }
        let r = readSome(b[0].outH, "stdout", ref buf, max);
        endUse(mem.addr(b[0].outState), mem.addr(b[0].outH));
        r
    }

    fn readStderr(view self, ref List<u8> buf, int max = 65536) : int ! ProcessError unsafe {
        let b = self.b;
        if !beginUse(mem.addr(b[0].errState), mem.addr(b[0].errH)) { return ProcessError.NotPiped("stderr"); }
        let r = readSome(b[0].errH, "stderr", ref buf, max);
        endUse(mem.addr(b[0].errState), mem.addr(b[0].errH));
        r
    }

    // pollStdout waits at most timeoutMs milliseconds (negative: as long as
    // it takes) for stdout to have something to read, and reports whether
    // it has: then readStdout returns at once, with bytes or 0 at the end.
    fn pollStdout(view self, int timeoutMs) : bool ! ProcessError unsafe {
        let b = self.b;
        if !beginUse(mem.addr(b[0].outState), mem.addr(b[0].outH)) { return ProcessError.NotPiped("stdout"); }
        let r = pollPipe(b[0].outH, "stdout", timeoutMs);
        endUse(mem.addr(b[0].outState), mem.addr(b[0].outH));
        r
    }

    fn pollStderr(view self, int timeoutMs) : bool ! ProcessError unsafe {
        let b = self.b;
        if !beginUse(mem.addr(b[0].errState), mem.addr(b[0].errH)) { return ProcessError.NotPiped("stderr"); }
        let r = pollPipe(b[0].errH, "stderr", timeoutMs);
        endUse(mem.addr(b[0].errState), mem.addr(b[0].errH));
        r
    }

    // readStdoutText reads stdout to its end. With stderr piped too, a
    // child that fills the stderr pipe waits for it to be read: use output
    // to read both.
    fn readStdoutText(view self) : str ! ProcessError unsafe {
        let b = self.b;
        if !beginUse(mem.addr(b[0].outState), mem.addr(b[0].outH)) { return ProcessError.NotPiped("stdout"); }
        let r = readToEnd(b[0].outH, "stdout");
        endUse(mem.addr(b[0].outState), mem.addr(b[0].outH));
        let s = r?;
        self.closeStdout();
        s
    }

    fn readStderrText(view self) : str ! ProcessError unsafe {
        let b = self.b;
        if !beginUse(mem.addr(b[0].errState), mem.addr(b[0].errH)) { return ProcessError.NotPiped("stderr"); }
        let r = readToEnd(b[0].errH, "stderr");
        endUse(mem.addr(b[0].errState), mem.addr(b[0].errH));
        let s = r?;
        self.closeStderr();
        s
    }

    // wait closes stdin, so a child reading it to its end can finish, and
    // waits for the child to end. A write another task has in flight is not
    // cut short: stdin is closed when it ends.
    fn wait(view self) : ExitStatus ! ProcessError unsafe {
        let done = self.b[0].status;
        if done != null { return done; }
        closeIn(self.b);
        let st = sysWait(self.b, true)?;
        if st == null { return ProcessError.Io("wait returned early"); }
        self.b[0].status = st;
        st
    }

    // tryWait returns the exit status if the child has ended, or null
    // without waiting.
    fn tryWait(view self) : ExitStatus? ! ProcessError unsafe {
        let done = self.b[0].status;
        if done != null { return done; }
        let st = sysWait(self.b, false)?;
        if st != null { self.b[0].status = st; }
        st
    }

    // kill ends the child at once: SIGKILL on Linux and macOS,
    // TerminateProcess (exit code 1) on Windows. Killing a child that has
    // already been waited for does nothing.
    fn kill(view self) : void ! ProcessError unsafe {
        if self.b[0].status != null { return; }
        sysKill(self.b)
    }

    // terminate asks the child to end: SIGTERM on Linux and macOS, which it
    // may catch to clean up first. Windows has no such request for any
    // program: there terminate ends it as kill does. Terminating a child
    // that has already been waited for does nothing.
    fn terminate(view self) : void ! ProcessError unsafe {
        if self.b[0].status != null { return; }
        sysTerminate(self.b)
    }

    // output writes input to stdin (when it is piped) and reads stdout and
    // stderr (those piped) at the same time, so a child writing a lot to
    // both never waits on a full pipe, then waits for the child to end.
    fn output(view self, view str input = "") : Output ! ProcessError unsafe {
        let (o, e) = sysCollect(self.b, input)?;
        let st = self.wait()?;
        Output { status: st, stdout: o, stderr: e }
    }

    fn clone(view self) : Child unsafe {
        core.atomicAdd(mem.addr(self.b[0].rc), 1);
        Child { b: self.b }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.b[0].rc), -1) != 1 { return; }
        closeIn(self.b);
        sysClose(self.b[0].outH);
        sysClose(self.b[0].errH);
        sysRelease(self.b);
        mem.free(self.b);
    }

    fn format(view self, ref StrBuf b, str spec) unsafe { ref b.write("Child(pid {self.b[0].id})"); }
}

// closeIn closes stdin now, or has the last write in flight close it.
fn closeIn(*Proc p) unsafe { closePipe(mem.addr(p[0].inState), mem.addr(p[0].inH)); }

fn beginWrite(*Proc p) : bool unsafe { beginUse(mem.addr(p[0].inState), mem.addr(p[0].inH)) }

fn endWrite(*Proc p) unsafe { endUse(mem.addr(p[0].inState), mem.addr(p[0].inH)); }

// closePipe closes the pipe handle at h now, or has the last read or
// write in flight on it close it; state counts those and holds the flags.
fn closePipe(*int state, *int h) unsafe {
    loop {
        let s = core.atomicLoad(state);
        if (s & IN_CLOSING) != 0 { break; }
        if core.atomicCas(state, s, s | IN_CLOSING) { break; }
    }
    finishClose(state, h);
}

// finishClose closes the pipe if closing was asked for and nothing is in
// flight on it, unless that was done already.
fn finishClose(*int state, *int h) unsafe {
    if core.atomicCas(state, IN_CLOSING, IN_CLOSING | IN_CLOSED) {
        sysClose(h[0]);
        h[0] = -1;
    }
}

// beginUse counts a read or write in flight on a pipe, or returns false
// once the pipe is being closed. Each true is matched by an endUse.
fn beginUse(*int state, *int h) : bool unsafe {
    let old = core.atomicAdd(state, 1);
    if (old & IN_CLOSING) == 0 { return true; }
    endUse(state, h);
    false
}

fn endUse(*int state, *int h) unsafe {
    let old = core.atomicAdd(state, -1);
    if old == IN_CLOSING + 1 { finishClose(state, h); }
}

fn writeIn(*Proc p, *u8 d, int n) : void ! ProcessError unsafe {
    if !beginWrite(p) { return ProcessError.NotPiped("stdin"); }
    let r = writeAll(p[0].inH, d, n);
    endWrite(p);
    r?;
}

fn pollPipe(int h, str name, int timeoutMs) : bool ! ProcessError unsafe {
    if h < 0 { return ProcessError.NotPiped(name); }
    let r = sysPoll(h, timeoutMs);
    if r < 0 { return ProcessError.Io("{name}: poll failed"); }
    r > 0
}

fn writeAll(int h, *u8 p, int n) : void ! ProcessError unsafe {
    if h < 0 { return ProcessError.NotPiped("stdin"); }
    var off = 0;
    while off < n {
        let w = sysWrite(h, mem.offset(p, off), n - off);
        if w == -2 { return ProcessError.Io("stdin: the child closed it"); }
        if w < 0 { return ProcessError.Io("stdin: write failed"); }
        off += w;
    }
}

fn readSome(int h, str name, ref List<u8> buf, int max) : int ! ProcessError unsafe {
    if h < 0 { return ProcessError.NotPiped(name); }
    if max <= 0 { return 0; }
    // read straight into the list's room: a [65536]u8 local would be
    // zeroed on every call (#301)
    let want = max < 65536 ? max : 65536;
    ref buf.reserve(want);
    let d = buf.asSlice().data();
    let n = sysRead(h, mem.offset(d, buf.len()), want);
    if n < 0 { return ProcessError.Io("{name}: read failed"); }
    if n == 0 { return 0; }
    mem.write(mem.addr(buf), 0, List<u8>.fromRaw(d, buf.len() + n, buf.capacity()));
    n
}

fn readToEnd(int h, str name) : str ! ProcessError unsafe {
    if h < 0 { return ProcessError.NotPiped(name); }
    var s = Sink { data: mem.null<u8>(), len: 0, cap: 0 };
    loop {
        ref s.reserve(65536);
        let n = sysRead(h, mem.offset(s.data, s.len), s.cap - s.len);
        if n < 0 {
            ref s.free();
            return ProcessError.Io("{name}: read failed");
        }
        if n == 0 { break; }
        s.len += n;
    }
    ref s.take()
}

// Sink collects output in a str block, so reads go straight into the
// string they become: no copy per chunk.
struct Sink {
    *u8 data;   // 16 bytes into a str block, as in StrBuf
    int len;
    int cap;
}

impl Sink {
    fn reserve(ref self, int extra) unsafe {
        let need = self.len + extra;
        if need <= self.cap { return; }
        var c = self.cap * 2;
        if c < need { c = need; }
        if mem.isNull(self.data) {
            self.data = mem.offset(core.allocStrBlock(c), 16);
        } else {
            let block = core.realloc(mem.offset(self.data, -16), 16 + c + 1);
            if mem.isNull(block) { panic("out of memory"); }
            mem.cast<i64>(block)[1] = c;
            self.data = mem.offset(block, 16);
        }
        self.cap = c;
    }

    fn take(ref self) : str unsafe {
        if self.len == 0 {
            ref self.free();
            return "";
        }
        let d = self.data;
        d[self.len] = 0;
        let s = core.makeStr(d, self.len, mem.offset(d, -16));
        self.data = mem.null<u8>();
        self.len = 0;
        self.cap = 0;
        s
    }

    fn free(ref self) unsafe {
        if !mem.isNull(self.data) { core.free(mem.offset(self.data, -16)); }
        self.data = mem.null<u8>();
        self.len = 0;
        self.cap = 0;
    }
}
