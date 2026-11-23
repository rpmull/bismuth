// pty numbers for macOS.

@cname("pipe") extern c fn c_pipe(*i32 fds) : i32;

const O_NOCTTY = 131072;        // 0x20000
const O_CLOEXEC = 16777216;     // 0x1000000
const O_NONBLOCK = 4;
const OPENPT_FLAGS = 0;         // posix_openpt takes O_RDWR and O_NOCTTY only
const EAGAIN = 35;
const SIG_SETMASK = 3;
const TIOCSCTTY = 536900705;    // _IO('t', 97)
const TIOCSWINSZ = 2148037735;  // _IOW('t', 103, struct winsize)
const TIOCPTYGNAME = 1082160211; // _IOR('t', 83, char[128])

// slaveName is the path of the master's slave side, /dev/ttysNNN.
fn slaveName(i32 m) : str ! PtyError unsafe {
    var [16]int buf;
    let p = mem.cast<u8>(mem.addr(buf));
    if c_ioctl(m, TIOCPTYGNAME, p) != 0 { return PtyError.Io("TIOCPTYGNAME: {errText(errno())}"); }
    core.strFromBytes(p, core.strlen(p))
}

// No pipe2 on macOS.
fn makePipe(*i32 fds) : i32 unsafe {
    if c_pipe(fds) != 0 { return -1; }
    c_fcntl(fds[0], F_SETFD, FD_CLOEXEC);
    c_fcntl(fds[1], F_SETFD, FD_CLOEXEC);
    0
}

// cloexecFrom marks every descriptor from `from` below limit
// close-on-exec (macOS has no close_range).
fn cloexecFrom(int from, int limit) unsafe { cloexecLoop(from, limit); }
