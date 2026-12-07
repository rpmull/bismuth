// pty: pseudo-terminals, for running a shell or any other program that
// wants a terminal (line editing, colors, job control) and talking to it
// as a terminal emulator does.
//
//   var opts = pty.Options { size: { cols: 120, rows: 40 } };
//   ref opts.setEnv("TERM", "xterm-256color");
//   let p = pty.start(["/bin/sh"], opts)?;
//   p.write("echo hi; exit\n")?;
//   var List<u8> buf = [];
//   while p.read(ref buf)? > 0 { }          // 0: the terminal is closed
//   let status = p.wait()?;
//
// The child runs with the terminal as its stdin, stdout and stderr and,
// on Linux and macOS, as its controlling terminal, in a session of its own
// (setsid). What it writes comes out of read, with the terminal's
// processing: "\n" arrives as "\r\n", input is echoed unless the program
// turns that off. On Windows the terminal is a ConPTY pseudoconsole
// (Windows 10 1809 or later), whose output is VT text: it repaints the
// screen with escape sequences rather than passing the program's bytes
// through.
//
// A Pty can be shared between tasks (clone): one may read while another
// writes, resizes, kills or waits. Per OS: pty_unix.bi (posix_openpt,
// fork and exec), pty_linux.bi, pty_darwin.bi and pty_windows.bi
// (CreatePseudoConsole, CreateProcessW).

import std.os.process;

// Size is a terminal's size in character cells.
struct Size {
    int cols = 80;
    int rows = 24;
}

enum PtyError {
    Unsupported(str reason),    // no pseudo-terminals here (Windows before 10 1809)
    NotFound(str path),         // the program, or the working directory
    PermissionDenied(str path),
    InvalidInput(str reason),   // an empty argument list, a NUL byte, a bad size or variable name
    Closed,                     // the terminal was closed (close), or hung up
    Cancelled,                  // the task waiting on it was cancelled
    Io(str message),
}

// Options for start. The child gets the terminal at size, this process's
// working directory and environment changed by clearEnv and env (as
// process.Options does). Nothing sets TERM: a terminal emulator sets it to
// what it understands, such as "xterm-256color".
struct Options {
    Size                 size     = {};
    str?                 cwd      = null;
    bool                 clearEnv = false;   // start from an empty environment
    List<process.EnvVar> env      = [];      // applied in order, after clearEnv

    fn setEnv(ref self, str name, str value) { ref self.env.push(process.EnvVar { name: name, value: value }); }
    fn removeEnv(ref self, str name) { ref self.env.push(process.EnvVar { name: name, value: null }); }
}

// Pty is a pseudo-terminal with a program running in it. Copies made with
// clone share it; when the last one goes away the terminal is closed (on
// Linux and macOS that hangs up the child's session, which ends a shell),
// but the child is not waited for.
struct Pty {
    priv *Term b;
}

// Term is the state behind a Pty.
struct Term {
    int rc     = 1;
    int use    = 0;     // 2 per call in progress, plus 1 once close() was called
    int fd     = -1;    // the master on Linux and macOS; on Windows the output pipe's read end
    int inH    = -1;    // Windows: the input pipe's write end
    int hpc    = 0;     // Windows: the pseudoconsole (HPCON), 0 once closed
    int lock   = 0;     // Windows: held while hpc is used
    int waiter = 0;     // Windows: the thread pool wait for the child's exit
    int pid    = 0;
    int handle = 0;     // Windows: the process handle
    int cols   = 80;
    int rows   = 24;
    process.ExitStatus? status = null;
}

const MAX_CELLS = 32767;

// start starts argv[0] with the arguments after it in a new
// pseudo-terminal. A program name without a path separator is looked up
// in PATH (the child's, when opts.env sets it). There is no shell: run
// one for a command line, ["/bin/sh", "-c", line] or
// ["cmd.exe", "/d", "/s", "/c", line].
fn start(view List<str> argv, view Options opts = {}) : Pty ! PtyError unsafe {
    let po = process.Options { cwd: opts.cwd, clearEnv: opts.clearEnv, env: opts.env };
    match process.checkInput(argv, po) {
        Ok(v) => {},
        Err(e) => { return fromProcess(e); },
    }
    checkSize(opts.size.cols, opts.size.rows)?;
    let t = mem.alloc<Term>(1);
    mem.write(t, 0, Term { cols: opts.size.cols, rows: opts.size.rows });
    match sysSpawn(t, argv, opts, po) {
        Ok(v) => {},
        Err(e) => {
            mem.free(t);
            return e;
        },
    }
    Pty { b: t }
}

fn checkSize(int cols, int rows) : void ! PtyError {
    if cols < 1 || rows < 1 || cols > MAX_CELLS || rows > MAX_CELLS {
        return PtyError.InvalidInput("terminal size {cols}x{rows}");
    }
}

fn fromProcess(process.ProcessError e) : PtyError {
    match e {
        NotFound(p) => PtyError.NotFound(p),
        PermissionDenied(p) => PtyError.PermissionDenied(p),
        InvalidInput(r) => PtyError.InvalidInput(r),
        NotPiped(s) => PtyError.Io("{s} is not piped"),
        Io(m) => PtyError.Io(m),
    }
}

impl Pty {
    // pid is the child's process id.
    fn pid(view self) : int unsafe { self.b[0].pid }

    // size is the terminal's size, as start or the last resize set it.
    fn size(view self) : Size unsafe { Size { cols: self.b[0].cols, rows: self.b[0].rows } }

    // read appends at most max bytes of the terminal's output to buf,
    // waiting until some arrive, and returns how many: 0 once the terminal
    // is closed, when the child and every program that inherited the
    // terminal from it have ended (on Windows, when the child has ended),
    // or close was called. In a task the wait parks the task (on Windows
    // it hands its thread over, see blocking), so other tasks run.
    fn read(view self, ref List<u8> buf, int max = 65536) : int ! PtyError unsafe {
        let t = self.b;
        if !enter(t) { return 0; }
        let r = sysRead(t, ref buf, max);
        leave(t);
        r
    }

    // readAll reads the terminal's output until it is closed.
    fn readAll(view self) : str ! PtyError unsafe {
        var List<u8> buf = [];
        loop {
            if self.read(ref buf)? == 0 { break; }
        }
        core.strFromBytes(mem.cast<u8>(buf.asSlice().data()), buf.len)
    }

    // write sends data to the terminal as typed input: "\r" is Enter, "\x03"
    // Ctrl+C (an interrupt, unless the program turned that off), "\x04"
    // Ctrl+D (the end of input for a program reading lines).
    fn write(view self, view str data) : void ! PtyError unsafe {
        let t = self.b;
        if !enter(t) { return PtyError.Closed; }
        let r = sysWrite(t, data.cstr(), data.len);
        leave(t);
        r
    }

    fn writeBytes(view self, view List<u8> data) : void ! PtyError unsafe {
        let t = self.b;
        if !enter(t) { return PtyError.Closed; }
        let r = sysWrite(t, mem.cast<u8>(data.asSlice().data()), data.len);
        leave(t);
        r
    }

    // resize sets the terminal's size; the program in it is told
    // (SIGWINCH on Linux and macOS).
    fn resize(view self, int cols, int rows) : void ! PtyError unsafe {
        checkSize(cols, rows)?;
        let t = self.b;
        if !enter(t) { return PtyError.Closed; }
        let r = sysResize(t, cols, rows);
        leave(t);
        r?;
        t[0].cols = cols;
        t[0].rows = rows;
    }

    // kill ends the child at once: SIGKILL on Linux and macOS,
    // TerminateProcess on Windows. Another task's read in progress returns
    // 0 once the terminal closes. Killing a child that has been waited for
    // does nothing.
    fn kill(view self) : void ! PtyError unsafe {
        if self.b[0].status != null { return; }
        sysKill(self.b)
    }

    // wait waits for the child to end and returns how it ended. In a task
    // it hands its thread over first (blocking), so other tasks run.
    fn wait(view self) : process.ExitStatus ! PtyError unsafe {
        let done = self.b[0].status;
        if done != null { return done; }
        let st = sysWait(self.b, true)?;
        if st == null { return PtyError.Io("wait returned early"); }
        self.b[0].status = st;
        st
    }

    // tryWait returns how the child ended if it has, or null without
    // waiting.
    fn tryWait(view self) : process.ExitStatus? ! PtyError unsafe {
        let done = self.b[0].status;
        if done != null { return done; }
        let st = sysWait(self.b, false)?;
        if st != null { self.b[0].status = st; }
        st
    }

    // close closes the terminal: reads in progress return 0 and later
    // reads, writes and resizes fail or return 0. On Linux and macOS the
    // child's session is hung up (SIGHUP), on Windows the pseudoconsole is
    // closed, which ends the programs attached to it. The child can still
    // be waited for.
    fn close(view self) unsafe { closeTerm(self.b); }

    fn clone(view self) : Pty unsafe {
        core.atomicAdd(mem.addr(self.b[0].rc), 1);
        Pty { b: self.b }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.b[0].rc), -1) != 1 { return; }
        closeTerm(self.b);
        sysRelease(self.b);
        mem.free(self.b);
    }

    fn format(view self, ref StrBuf b, str spec) unsafe { ref b.write("Pty(pid {self.b[0].pid})"); }
}

// enter starts a call that uses the terminal, or returns false once it
// is closed. Each true is matched by a leave; the terminal's handles stay
// open until the last call in progress ends, so a call never meets a
// closed handle or a number the OS has given to another file.
fn enter(*Term t) : bool unsafe {
    let at = mem.addr(t[0].use);
    loop {
        let u = core.atomicLoad(at);
        if (u & 1) != 0 { return false; }
        if core.atomicCas(at, u, u + 2) { return true; }
    }
}

// leave ends a call; the last one to end after close() closes the handles.
fn leave(*Term t) unsafe {
    if core.atomicAdd(mem.addr(t[0].use), -2) == 3 { sysFinish(t); }
}

// closeTerm marks the terminal closed: with no call in progress it closes
// the handles now, else it wakes the calls (sysWake) and the last one
// closes them. It holds the terminal as a call of its own while it wakes
// them, so a woken call ending on another thread cannot close the handles
// (and let the OS give their numbers away) before sysWake is done.
fn closeTerm(*Term t) unsafe {
    let at = mem.addr(t[0].use);
    var u = 0;
    loop {
        u = core.atomicLoad(at);
        if (u & 1) != 0 { return; }
        if core.atomicCas(at, u, u + 3) { break; }
    }
    if u != 0 { sysWake(t); }
    leave(t);
}
