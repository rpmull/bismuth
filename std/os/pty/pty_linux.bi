// pty numbers for Linux (glibc).

@cname("ptsname_r") extern c fn c_ptsname_r(i32 fd, *u8 buf, u64 len) : i32;
@cname("pipe2") extern c fn c_pipe2(*i32 fds, i32 flags) : i32;
@cname("syscall") extern c fn c_syscall(int n, ...) : int;

const O_NOCTTY = 256;
const O_CLOEXEC = 524288;
const O_NONBLOCK = 2048;
const OPENPT_FLAGS = 524288;    // O_CLOEXEC
const EAGAIN = 11;
const SIG_SETMASK = 2;
const TIOCSCTTY = 21518;        // 0x540E
const TIOCSWINSZ = 21524;       // 0x5414
const SYS_CLOSE_RANGE = 436;    // the same number on x86-64 and arm64
const CLOSE_RANGE_CLOEXEC = 4;

// slaveName is the path of the master's slave side, /dev/pts/N.
fn slaveName(i32 m) : str ! PtyError unsafe {
    var [8]int buf;
    let p = mem.cast<u8>(mem.addr(buf));
    let e = c_ptsname_r(m, p, 64);
    if e != 0 { return PtyError.Io("ptsname_r: {errText(int(e))}"); }
    core.strFromBytes(p, core.strlen(p))
}

fn makePipe(*i32 fds) : i32 unsafe { c_pipe2(fds, i32(O_CLOEXEC)) }

// cloexecFrom marks every descriptor from `from` on close-on-exec: one
// close_range call (Linux 5.11), or one fcntl per number below limit.
fn cloexecFrom(int from, int limit) unsafe {
    if c_syscall(SYS_CLOSE_RANGE, u32.wrap(from), u32.wrap(-1), u32(CLOSE_RANGE_CLOEXEC)) == 0 { return; }
    cloexecLoop(from, limit);
}
