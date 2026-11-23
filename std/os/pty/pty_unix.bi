// pty on Linux and macOS: posix_openpt, then fork and exec, with the
// child made a session leader whose controlling terminal is the slave
// side (setsid, TIOCSCTTY: posix_spawn can do the first but not the
// second on macOS). The master is non-blocking, and a read or write that
// would block waits in the scheduler's poller, as sockets do. The numbers
// that differ are in pty_linux.bi and pty_darwin.bi.

import std.os;
import std.os.process;
import std.io.fs;

@cname("posix_openpt") extern c fn c_posix_openpt(i32 flags) : i32;
@cname("grantpt") extern c fn c_grantpt(i32 fd) : i32;
@cname("unlockpt") extern c fn c_unlockpt(i32 fd) : i32;
@cname("open") extern c fn c_open(*u8 path, i32 flags, ...) : i32;
@cname("close") extern c fn c_close(i32 fd) : i32;
@cname("ioctl") extern c fn c_ioctl(i32 fd, u64 request, ...) : i32;
@cname("fcntl") extern c fn c_fcntl(i32 fd, i32 cmd, ...) : i32;
@cname("fork") extern c fn c_fork() : i32;
@cname("setsid") extern c fn c_setsid() : i32;
@cname("dup2") extern c fn c_dup2(i32 fd, i32 to) : i32;
@cname("chdir") extern c fn c_chdir(*u8 path) : i32;
@cname("execve") extern c fn c_execve(*u8 path, **u8 argv, **u8 envp) : i32;
@cname("_exit") extern c fn c_exit(i32 code);
@cname("sigemptyset") extern c fn c_sigemptyset(*u8 set) : i32;
@cname("sigprocmask") extern c fn c_sigprocmask(i32 how, *u8 set, *u8 old) : i32;
@cname("signal") extern c fn c_signal(i32 sig, *u8 handler) : *u8;
@cname("waitpid") extern c fn c_waitpid(i32 pid, *i32 status, i32 options) : i32;
@cname("kill") extern c fn c_kill(i32 pid, i32 sig) : i32;
@cname("poll") extern c fn c_poll(*u8 fds, u64 n, i32 timeout) : i32;
@cname("access") extern c fn c_access(*u8 path, i32 mode) : i32;
@cname("getdtablesize") extern c fn c_getdtablesize() : i32;
@cname("strerror") extern c fn c_strerror(i32 e) : *u8;

const O_RDWR = 2;
const F_SETFD = 2;
const F_GETFL = 3;
const F_SETFL = 4;
const FD_CLOEXEC = 1;
const X_OK = 1;
const EINTR = 4;
const EIO = 5;
const ESRCH = 3;
const ENOENT = 2;
const EACCES = 13;
const ECHILD = 10;
const SIGKILL = 9;
const WNOHANG = 1;
const POLLIN = 1;
const POLLOUT = 4;
const MAX_CLOSE = 65536;

fn errno() : int unsafe { int(core.errnoPtr()[0]) }

fn errText(int e) : str unsafe {
    let m = c_strerror(i32.wrap(e));
    core.strFromBytes(m, core.strlen(m))
}

fn sysSpawn(*Term t, view List<str> argv, view Options opts, view process.Options po) : void ! PtyError unsafe {
    let m = c_posix_openpt(O_RDWR | O_NOCTTY | OPENPT_FLAGS);
    if m < 0 { return PtyError.Io("posix_openpt: {errText(errno())}"); }
    t[0].fd = int(m);
    let r = spawnOn(t, m, argv, opts, po);
    if r.isErr() {
        c_close(m);
        t[0].fd = -1;
    }
    r
}

fn spawnOn(*Term t, i32 m, view List<str> argv, view Options opts, view process.Options po) : void ! PtyError unsafe {
    c_fcntl(m, F_SETFD, FD_CLOEXEC);
    if c_grantpt(m) != 0 { return PtyError.Io("grantpt: {errText(errno())}"); }
    if c_unlockpt(m) != 0 { return PtyError.Io("unlockpt: {errText(errno())}"); }
    let name = slaveName(m)?;
    let s = c_open(name.cstr(), O_RDWR | O_NOCTTY | O_CLOEXEC);
    if s < 0 { return PtyError.Io("{name}: {errText(errno())}"); }
    // the parent's copy of the slave closes after the fork, so the master
    // reads the end once the child's side is closed
    defer c_close(s);
    c_fcntl(s, F_SETFD, FD_CLOEXEC);
    setWinsize(m, t[0].cols, t[0].rows)?;

    let path = findProgram(argv[0], opts)?;

    // everything the child needs is built before the fork: between fork and
    // exec it makes system calls only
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
    process.buildEnv(po, ref envs, ref added);
    let envp = mem.cast<*u8>(envs.asSlice().data());
    let dir = opts.cwd;
    let cwd = dir != null ? dir.cstr() : mem.null<u8>();
    let pathC = path.cstr();
    let limit = closeLimit();

    // the child reports a failed chdir or exec through this pipe, which
    // closes on exec: nothing read means the program is running
    var [2]i32 ep;
    if makePipe(mem.cast<i32>(mem.addr(ep))) != 0 { return PtyError.Io("pipe: {errText(errno())}"); }
    let pid = c_fork();
    if pid == 0 {
        childExec(s, cwd, pathC, cargv, envp, ep[1], limit);
        c_exit(127);
    }
    c_close(ep[1]);
    if pid < 0 {
        let e = errno();
        c_close(ep[0]);
        return PtyError.Io("fork: {errText(e)}");
    }
    var [2]i32 msg;
    var got = 0;
    loop {
        let n = core.read(ep[0], mem.cast<u8>(mem.addr(msg)), 8);
        if n >= 0 || errno() != EINTR {
            got = n;
            break;
        }
    }
    c_close(ep[0]);
    if got == 8 {
        var i32 st = 0;
        while c_waitpid(pid, mem.addr(st), 0) < 0 && errno() == EINTR { }
        let e = int(msg[1]);
        if msg[0] == 1 {
            if dir != null && (e == ENOENT || e == 20) { return PtyError.NotFound(dir); } // ENOTDIR 20
            return PtyError.Io("chdir {dir ?? ""}: {errText(e)}");
        }
        if e == ENOENT { return PtyError.NotFound(argv[0]); }
        if e == EACCES { return PtyError.PermissionDenied(argv[0]); }
        return PtyError.Io("{argv[0]}: {errText(e)}");
    }
    t[0].pid = int(pid);
    let fl = c_fcntl(m, F_GETFL);
    c_fcntl(m, F_SETFL, fl | O_NONBLOCK);
}

// childExec runs in the child between fork and exec: system calls only,
// no allocation (another thread may have held the allocator's lock).
fn childExec(i32 s, *u8 cwd, *u8 path, **u8 argv, **u8 envp, i32 errFd, int limit) unsafe {
    c_setsid();
    // the slave becomes the controlling terminal of the new session
    c_ioctl(s, TIOCSCTTY, 0);
    c_dup2(s, 0);
    c_dup2(s, 1);
    c_dup2(s, 2);
    // the parent's other descriptors (std's files and sockets are not
    // close-on-exec) must not reach the program
    cloexecFrom(3, limit);
    // no signals blocked, none ignored: exec keeps both
    var [16]int set;
    let sp = mem.cast<u8>(mem.addr(set));
    c_sigemptyset(sp);
    c_sigprocmask(SIG_SETMASK, sp, mem.null<u8>());
    var sig = 1;
    while sig < 32 {
        c_signal(i32.wrap(sig), mem.null<u8>());
        sig += 1;
    }
    if !mem.isNull(cwd) && c_chdir(cwd) != 0 { report(errFd, 1); }
    c_execve(path, argv, envp);
    report(errFd, 2);
}

fn report(i32 errFd, i32 stage) unsafe {
    var [2]i32 msg;
    let p = mem.cast<i32>(mem.addr(msg));
    p[0] = stage;
    p[1] = core.errnoPtr()[0];
    core.write(errFd, mem.cast<u8>(p), 8);
    c_exit(127);
}

// cloexecLoop marks descriptors from..limit close-on-exec, one at a time
// (fcntl on a number that is not open fails at once).
fn cloexecLoop(int from, int limit) unsafe {
    var fd = from;
    while fd < limit {
        c_fcntl(i32.wrap(fd), F_SETFD, FD_CLOEXEC);
        fd += 1;
    }
}

// closeLimit is one more than the highest descriptor the child may have
// inherited, at most MAX_CLOSE.
fn closeLimit() : int unsafe {
    let n = int(c_getdtablesize());
    if n <= 0 || n > MAX_CLOSE { return MAX_CLOSE; }
    n
}

// findProgram resolves name as execvp would, in the child's PATH.
fn findProgram(view str name, view Options opts) : str ! PtyError unsafe {
    if name.contains("/") { return name; }
    var str? search = null;
    if !opts.clearEnv { search = os.env("PATH"); }
    for e in opts.env {
        if e.name == "PATH" { search = e.value; }
    }
    var denied = false;
    for d in (search ?? "/usr/bin:/bin").split(":") {
        let cand = d.isEmpty() ? "./{name}" : "{d}/{name}";
        if c_access(cand.cstr(), 0) != 0 || fs.isDirPath(cand) { continue; }
        if c_access(cand.cstr(), X_OK) == 0 { return cand; }
        denied = true;
    }
    if denied { return PtyError.PermissionDenied(name); }
    PtyError.NotFound(name)
}

// setWinsize sets the size on the terminal fd: struct winsize is rows,
// cols, then two pixel sizes, all u16.
fn setWinsize(i32 fd, int cols, int rows) : void ! PtyError unsafe {
    var int ws = 0;
    let p = mem.cast<u16>(mem.addr(ws));
    p[0] = u16.wrap(rows);
    p[1] = u16.wrap(cols);
    if c_ioctl(fd, TIOCSWINSZ, mem.cast<u8>(p)) != 0 { return PtyError.Io("TIOCSWINSZ: {errText(errno())}"); }
}

fn sysResize(*Term t, int cols, int rows) : void ! PtyError unsafe { setWinsize(i32.wrap(t[0].fd), cols, rows) }

// waitFd waits until the master is readable (write false) or writable:
// 0 when it is, 1 once close() was called, 2 when the task was cancelled.
// A task waits in the scheduler's poller; elsewhere poll() in slices of
// 50 ms notices close().
fn waitFd(*Term t, bool write) : int unsafe {
    let fd = t[0].fd;
    let closing = mem.addr(t[0].use);
    if core.inTask() {
        let r = core.waitIoUnless(fd, write, 0, closing);
        if r == core.WAKE_OK { return 0; }
        if r == core.WAKE_CLOSED { return 1; }
        if r == core.WAKE_CANCEL { return 2; }
        if r >= 0 { return 0; }
    }
    // struct pollfd: i32 fd, i16 events, i16 revents
    var int pfd = 0;
    let p = mem.cast<u8>(mem.addr(pfd));
    loop {
        if core.taskCancelled() { return 2; }
        if (core.atomicLoad(closing) & 1) != 0 { return 1; }
        mem.cast<i32>(p)[0] = i32.wrap(fd);
        mem.cast<i16>(mem.offset(p, 4))[0] = write ? i16(POLLOUT) : i16(POLLIN);
        mem.cast<i16>(mem.offset(p, 6))[0] = 0;
        let r = c_poll(p, 1, 50);
        if r > 0 { return 0; }
        if r < 0 && errno() != EINTR { return 0; } // the read or write says what is wrong
    }
}

fn sysRead(*Term t, ref List<u8> buf, int max) : int ! PtyError unsafe {
    if max <= 0 { return 0; }
    let want = max < 65536 ? max : 65536;
    ref buf.reserve(want);
    let d = buf.asSlice().data();
    loop {
        let n = core.read(i32.wrap(t[0].fd), mem.offset(d, buf.len()), want);
        if n > 0 {
            mem.write(mem.addr(buf), 0, List<u8>.fromRaw(d, buf.len() + n, buf.capacity()));
            return n;
        }
        if n == 0 { return 0; }
        let e = errno();
        // Linux: every descriptor of the slave side is closed
        if e == EIO { return 0; }
        if e == EINTR { continue; }
        if e != EAGAIN { return PtyError.Io("read: {errText(e)}"); }
        let w = waitFd(t, false);
        if w == 1 { return 0; }
        if w == 2 { return PtyError.Cancelled; }
    }
}

fn sysWrite(*Term t, *u8 p, int n) : void ! PtyError unsafe {
    var off = 0;
    while off < n {
        let w = core.write(i32.wrap(t[0].fd), mem.offset(p, off), n - off);
        if w > 0 {
            off += w;
            continue;
        }
        let e = errno();
        if w < 0 && e == EINTR { continue; }
        if w == 0 || e == EAGAIN {
            let r = waitFd(t, true);
            if r == 1 { return PtyError.Closed; }
            if r == 2 { return PtyError.Cancelled; }
            continue;
        }
        if e == EIO { return PtyError.Closed; }
        return PtyError.Io("write: {errText(e)}");
    }
}

fn sysKill(*Term t) : void ! PtyError unsafe {
    if c_kill(i32.wrap(t[0].pid), SIGKILL) != 0 {
        let e = errno();
        if e != ESRCH { return PtyError.Io("kill: {errText(e)}"); }
    }
}

fn sysWait(*Term t, bool block) : process.ExitStatus? ! PtyError unsafe {
    let pid = i32.wrap(t[0].pid);
    var i32 s = 0;
    let sp = mem.addr(s);
    loop {
        let r = block ? blocking(() => c_waitpid(pid, sp, 0)) : c_waitpid(pid, sp, WNOHANG);
        if r == 0 { return null; }
        if r > 0 {
            if (int(s) & 255) == 127 { return null; } // stopped: still running
            return process.decodeStatus(s);
        }
        let e = errno();
        if e == EINTR { continue; }
        // another task's wait reaped it
        let done = t[0].status;
        if e == ECHILD && done != null { return done; }
        return PtyError.Io("waitpid: {errText(e)}");
    }
}

// sysWake wakes the tasks waiting on the master (with WAKE_CLOSED);
// threads polling notice the closed flag.
fn sysWake(*Term t) unsafe { core.pollClose(t[0].fd); }

// sysFinish closes the master, which hangs up the child's session.
fn sysFinish(*Term t) unsafe {
    let fd = t[0].fd;
    if fd < 0 { return; }
    core.pollClose(fd);
    c_close(i32.wrap(fd));
    t[0].fd = -1;
}

// sysRelease reaps the child if it has ended, so it does not linger as a
// zombie; a child still running is left alone.
fn sysRelease(*Term t) unsafe {
    if t[0].status == null && t[0].pid > 0 {
        var i32 s = 0;
        c_waitpid(i32.wrap(t[0].pid), mem.addr(s), WNOHANG);
    }
}
