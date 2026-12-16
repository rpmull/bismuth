// process on Linux and macOS: posix_spawn, pipes, poll and waitpid. The
// pipes, the environment and the spawn flags that differ are in
// process_linux.bi and process_darwin.bi.

@cname("posix_spawnp") extern c fn c_posix_spawnp(*i32 pid, *u8 file, *u8 actions, *u8 attr, **u8 argv, **u8 envp) : i32;
@cname("posix_spawn_file_actions_init") extern c fn c_actionsInit(*u8 fa) : i32;
@cname("posix_spawn_file_actions_destroy") extern c fn c_actionsDestroy(*u8 fa) : i32;
@cname("posix_spawn_file_actions_adddup2") extern c fn c_actionsDup2(*u8 fa, i32 fd, i32 to) : i32;
@cname("posix_spawn_file_actions_addclose") extern c fn c_actionsClose(*u8 fa, i32 fd) : i32;
@cname("posix_spawn_file_actions_addopen") extern c fn c_actionsOpen(*u8 fa, i32 fd, *u8 path, i32 flags, i32 mode) : i32;
@cname("posix_spawnattr_init") extern c fn c_attrInit(*u8 attr) : i32;
@cname("posix_spawnattr_destroy") extern c fn c_attrDestroy(*u8 attr) : i32;
@cname("posix_spawnattr_setflags") extern c fn c_attrSetFlags(*u8 attr, i16 flags) : i32;
@cname("posix_spawnattr_setsigmask") extern c fn c_attrSetSigmask(*u8 attr, *u8 set) : i32;
@cname("posix_spawnattr_setsigdefault") extern c fn c_attrSetSigdefault(*u8 attr, *u8 set) : i32;
@cname("sigemptyset") extern c fn c_sigemptyset(*u8 set) : i32;
@cname("sigaddset") extern c fn c_sigaddset(*u8 set, i32 sig) : i32;
@cname("signal") extern c fn c_signal(i32 sig, *u8 handler) : *u8;
@cname("waitpid") extern c fn c_waitpid(i32 pid, *i32 status, i32 options) : i32;
@cname("kill") extern c fn c_kill(i32 pid, i32 sig) : i32;
@cname("close") extern c fn c_close(i32 fd) : i32;
@cname("poll") extern c fn c_poll(*u8 fds, u64 n, i32 timeout) : i32;
@cname("fcntl") extern c fn c_fcntl(i32 fd, i32 cmd, ...) : i32;
@cname("access") extern c fn c_access(*u8 path, i32 mode) : i32;
@cname("strerror") extern c fn c_strerror(i32 e) : *u8;

const POSIX_SPAWN_SETPGROUP = 2;
const POSIX_SPAWN_SETSIGDEF = 4;
const POSIX_SPAWN_SETSIGMASK = 8;
const O_RDWR = 2;
const EINTR = 4;
const EPIPE = 32;
const ENOENT = 2;
const EACCES = 13;
const SIGKILL = 9;
const SIGTERM = 15;
const SIGPIPE = 13;
const WNOHANG = 1;
const POLLIN = 1;
const POLLOUT = 4;

fn errno() : int unsafe { int(core.errnoPtr()[0]) }

fn errText(int e) : str unsafe {
    let m = c_strerror(i32.wrap(e));
    core.strFromBytes(m, core.strlen(m))
}

fn sysClose(int h) unsafe {
    if h >= 0 { c_close(i32.wrap(h)); }
}

// sysRead reads up to n bytes: the count, 0 at the end, -1 on an error.
fn sysRead(int h, *u8 p, int n) : int unsafe {
    loop {
        let r = core.read(i32.wrap(h), p, n);
        if r >= 0 || errno() != EINTR { return r < 0 ? -1 : r; }
    }
}

// sysWrite writes up to n bytes: the count, -2 when the reader is gone,
// -1 on another error.
fn sysWrite(int h, *u8 p, int n) : int unsafe {
    loop {
        let w = core.write(i32.wrap(h), p, n);
        if w >= 0 { return w; }
        let e = errno();
        if e == EPIPE { return -2; }
        if e != EINTR { return -1; }
    }
}

// A write to a pipe whose reader has exited raises SIGPIPE, which would
// end this process: ignore it (SIG_IGN), as Rust's runtime does, so the
// write fails with EPIPE instead. A handler someone installed is kept.
fn ignoreSigpipe() unsafe {
    let old = c_signal(SIGPIPE, mem.offset(mem.null<u8>(), 1));
    if core.bitcast<int>(old) > 1 { c_signal(SIGPIPE, old); }
}

// stdioFor sets up child fd `fd` as s asks: through a pipe (this side
// returned in mine), the null device, or this process's own.
fn stdioFor(*u8 fa, Stdio s, i32 fd, ref int mine, ref List<int> close) : void ! ProcessError unsafe {
    match s {
        inherit => inheritFd(fa, fd),
        discard => { c_actionsOpen(fa, fd, "/dev/null".cstr(), O_RDWR, 0); },
        pipe => {
            var [2]i32 p;
            if makePipe(mem.cast<i32>(mem.addr(p))) != 0 { return ProcessError.Io("pipe: {errText(errno())}"); }
            // [0] reads, [1] writes: the child reads its stdin
            let child = fd == 0 ? p[0] : p[1];
            mine = int(fd == 0 ? p[1] : p[0]);
            ref close.push(int(child));
            c_actionsDup2(fa, child, fd);
        },
    }
}

fn sysSpawn(view List<str> argv, view Options opts) : Proc ! ProcessError unsafe {
    var c = Proc {};
    var [64]int faBuf;      // posix_spawn_file_actions_t: 80 bytes on glibc, a pointer on macOS
    var [64]int attrBuf;    // posix_spawnattr_t: 336 bytes on glibc
    var [16]int sigs;       // sigset_t: 128 bytes on glibc, 4 on macOS
    let fa = mem.cast<u8>(mem.addr(faBuf));
    let attr = mem.cast<u8>(mem.addr(attrBuf));
    let set = mem.cast<u8>(mem.addr(sigs));
    c_actionsInit(fa);
    c_attrInit(attr);
    defer {
        c_actionsDestroy(fa);
        c_attrDestroy(attr);
    }
    // the child starts with no signals blocked and SIGPIPE at its default,
    // whatever this process did with them
    c_sigemptyset(set);
    c_attrSetSigmask(attr, set);
    c_sigaddset(set, SIGPIPE);
    c_attrSetSigdefault(attr, set);
    // a new session makes the child the leader of a new process group too
    // (and setpgid would then fail); the attributes' process group is 0,
    // the child's own pid
    var group = 0;
    if opts.newSession {
        group = POSIX_SPAWN_SETSID;
    } else if opts.newProcessGroup {
        group = POSIX_SPAWN_SETPGROUP;
    }
    c_attrSetFlags(attr, i16.wrap(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | SPAWN_FLAGS | group));

    var List<int> childEnds = [];
    let r = spawnWith(argv, opts, ref c, fa, attr, ref childEnds);
    for fd in childEnds { c_close(i32.wrap(fd)); }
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

fn spawnWith(view List<str> argv, view Options opts, ref Proc c, *u8 fa, *u8 attr, ref List<int> childEnds) : void ! ProcessError unsafe {
    stdioFor(fa, opts.stdin, 0, ref c.inH, ref childEnds)?;
    stdioFor(fa, opts.stdout, 1, ref c.outH, ref childEnds)?;
    stdioFor(fa, opts.stderr, 2, ref c.errH, ref childEnds)?;
    if opts.stdin == .pipe { ignoreSigpipe(); }
    let cwd = opts.cwd;
    if cwd != null {
        if !addChdir(fa, cwd) { return ProcessError.Io("a working directory needs glibc 2.29 or later"); }
    }
    for fd in opts.passFds {
        if fd > 2 && c_fcntl(i32.wrap(fd), 1) < 0 { return ProcessError.InvalidInput("passFds: descriptor {fd} is not open"); }
    }
    closeOthers(fa, opts.passFds);

    // argv and envp: arrays of C strings, ending in null
    var cargv = mem.alloc<*u8>(argv.len + 1);
    defer mem.free(cargv);
    var i = 0;
    for a in argv {
        cargv[i] = a.cstr();
        i += 1;
    }
    cargv[i] = mem.null<u8>();

    var List<*u8> envs = [];
    var List<str> added = [];
    buildEnv(opts, ref envs, ref added);

    var i32 pid = 0;
    let err = c_posix_spawnp(mem.addr(pid), argv[0].cstr(), fa, attr, cargv, mem.cast<*u8>(envs.asSlice().data()));
    if err != 0 {
        let e = int(err);
        if e == ENOENT {
            if cwd != null && c_access(cwd.cstr(), 0) != 0 { return ProcessError.NotFound(cwd); }
            return ProcessError.NotFound(argv[0]);
        }
        if e == EACCES { return ProcessError.PermissionDenied(argv[0]); }
        return ProcessError.Io("{argv[0]}: {errText(e)}");
    }
    c.id = int(pid);
}

// buildEnv fills envs with the child's environment as C strings, ending
// in null, for opts.clearEnv and opts.env. This process's own strings are
// used as they are; only changed variables are built, and kept alive in
// added. std.os.pty builds its children's environment with it too.
fn buildEnv(view Options opts, ref List<*u8> envs, ref List<str> added) unsafe {
    if !opts.clearEnv {
        let ep = environ();
        var k = 0;
        while !mem.isNull(ep) && !mem.isNull(ep[k]) {
            ref envs.push(ep[k]);
            k += 1;
        }
    }
    for e in opts.env {
        let prefix = "{e.name}=";
        var j = 0;
        while j < envs.len {
            let p = envs[j];
            if core.strlen(p) >= prefix.len && core.memcmp(p, prefix.cstr(), prefix.len) == 0 {
                ref envs.remove(j);
            } else {
                j += 1;
            }
        }
        let v = e.value;
        if v != null {
            let kv = prefix.concat(v);
            ref envs.push(kv.cstr());
            ref added.push(kv);
        }
    }
    ref envs.push(mem.null<u8>());
}

fn decodeStatus(i32 s) : ExitStatus {
    let sig = int(s) & 127;
    if sig == 0 { return ExitStatus { code: (int(s) >> 8) & 255, signal: null }; }
    ExitStatus { code: null, signal: sig }
}

fn sysWait(*Proc c, bool block) : ExitStatus? ! ProcessError unsafe {
    var i32 s = 0;
    loop {
        let r = c_waitpid(i32.wrap(c[0].id), mem.addr(s), block ? 0 : WNOHANG);
        if r == 0 { return null; }
        if r > 0 {
            // stopped or continued (only reported with WUNTRACED): still running
            if (int(s) & 255) == 127 { return null; }
            return decodeStatus(s);
        }
        let e = errno();
        if e != EINTR { return ProcessError.Io("waitpid: {errText(e)}"); }
    }
}

fn sysKill(*Proc c) : void ! ProcessError unsafe { signalChild(c, SIGKILL) }

fn sysTerminate(*Proc c) : void ! ProcessError unsafe { signalChild(c, SIGTERM) }

fn signalChild(*Proc c, i32 sig) : void ! ProcessError unsafe {
    if c_kill(i32.wrap(c[0].id), sig) != 0 {
        let e = errno();
        if e != 3 { return ProcessError.Io("kill: {errText(e)}"); } // ESRCH: gone already
    }
}

// sysPoll waits at most ms milliseconds (negative: no limit) for h to be
// readable or at its end: 1 when it is, 0 when the time ran out, -1 on an
// error.
fn sysPoll(int h, int ms) : int unsafe {
    var [1]u64 pfd;
    let fds = mem.cast<u8>(mem.addr(pfd));
    let p = pollAt(fds, 0);
    p[0] = i32.wrap(h);
    p[1] = POLLIN;
    loop {
        let r = c_poll(fds, 1, i32.wrap(ms < 0 ? -1 : ms));
        if r >= 0 { return r > 0 ? 1 : 0; }
        if errno() != EINTR { return -1; }
    }
}

// sysRelease reaps the child if it has ended, so it does not linger as a
// zombie; a child still running is left alone.
fn sysRelease(*Proc c) unsafe {
    if c[0].status == null && c[0].id > 0 {
        var i32 s = 0;
        c_waitpid(i32.wrap(c[0].id), mem.addr(s), WNOHANG);
    }
}

// pollfd: i32 fd, i16 events, i16 revents
fn pollAt(*u8 fds, int i) : *i32 unsafe { mem.cast<i32>(mem.offset(fds, i * 8)) }
fn pollRevents(*u8 fds, int i) : int unsafe { int(mem.cast<i16>(mem.offset(fds, i * 8 + 6))[0]) }

// sysCollect feeds input to stdin while it reads stdout and stderr, with
// poll: whichever pipe is ready is served, so neither side waits on the other.
fn sysCollect(*Proc c, view str input) : (str, str) ! ProcessError unsafe {
    var out = Sink { data: mem.null<u8>(), len: 0, cap: 0 };
    var err = Sink { data: mem.null<u8>(), len: 0, cap: 0 };
    var inOff = 0;
    // stdin is fed as a write in flight (closed after it, see closeIn)
    var inH = -1;
    if beginWrite(c) {
        if c[0].inH >= 0 && input.len > 0 {
            inH = c[0].inH;
            let fl = c_fcntl(i32.wrap(inH), 3);                // F_GETFL
            c_fcntl(i32.wrap(inH), 4, fl | O_NONBLOCK);         // F_SETFL
        } else {
            endWrite(c);
            closeIn(c);
        }
    }
    var [3]u64 pfd;
    let fds = mem.cast<u8>(mem.addr(pfd));
    loop {
        // slot order: stdin, stdout, stderr, those still open
        var [3]int which;
        var n = 0;
        if inH >= 0 {
            let p = pollAt(fds, n);
            p[0] = i32.wrap(inH);
            p[1] = POLLOUT;
            which[n] = 0;
            n += 1;
        }
        if c[0].outH >= 0 {
            let p = pollAt(fds, n);
            p[0] = i32.wrap(c[0].outH);
            p[1] = POLLIN;
            which[n] = 1;
            n += 1;
        }
        if c[0].errH >= 0 {
            let p = pollAt(fds, n);
            p[0] = i32.wrap(c[0].errH);
            p[1] = POLLIN;
            which[n] = 2;
            n += 1;
        }
        if n == 0 { break; }
        if c_poll(fds, u64.wrap(n), -1) < 0 {
            let e = errno();
            if e == EINTR { continue; }
            ref out.free();
            ref err.free();
            if inH >= 0 { endFeed(c); }
            return ProcessError.Io("poll: {errText(e)}");
        }
        var k = 0;
        while k < n {
            if pollRevents(fds, k) != 0 {
                let w = which[k];
                if w == 0 {
                    let r = core.write(i32.wrap(inH), mem.offset(input.cstr(), inOff), input.len - inOff);
                    if r > 0 { inOff += r; }
                    // done, or the child stopped reading (EPIPE): either way stdin is finished
                    if inOff == input.len || (r < 0 && errno() != EAGAIN && errno() != EINTR) {
                        inH = -1;
                        endFeed(c);
                    }
                } else {
                    let ok = w == 1 ? drainOnce(ref c[0].outH, ref out) : drainOnce(ref c[0].errH, ref err);
                    if !ok {
                        ref out.free();
                        ref err.free();
                        if inH >= 0 { endFeed(c); }
                        return ProcessError.Io("{w == 1 ? "stdout" : "stderr"}: read failed");
                    }
                }
            }
            k += 1;
        }
    }
    (ref out.take(), ref err.take())
}

// endFeed ends sysCollect's write to stdin and closes it.
fn endFeed(*Proc c) unsafe {
    endWrite(c);
    closeIn(c);
}

// drainOnce reads what is ready from h into s, closing h at the end;
// false on an error.
fn drainOnce(ref int h, ref Sink s) : bool unsafe {
    ref s.reserve(65536);
    let r = core.read(i32.wrap(h), mem.offset(s.data, s.len), s.cap - s.len);
    if r > 0 {
        s.len += r;
        return true;
    }
    if r == 0 {
        c_close(i32.wrap(h));
        h = -1;
        return true;
    }
    let e = errno();
    e == EINTR || e == EAGAIN
}
