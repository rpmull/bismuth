// Readiness on Linux and macOS: poll(2) and fcntl(2).

@cname("poll") extern c fn cPoll(*u8 fds, u64 n, i32 timeout) : i32;
@cname("fcntl") extern c fn cFcntl(i32 fd, i32 cmd, i32 arg) : i32;

// pollOnce polls fd for up to ns nanoseconds.
fn pollOnce(int fd, bool write, int ns) : bool unsafe {
    // struct pollfd: i32 fd, i16 events, i16 revents; POLLIN 1, POLLOUT 4
    var int pfd = 0;
    let p = mem.cast<u8>(mem.addr(pfd));
    mem.cast<i32>(p)[0] = i32.wrap(fd);
    mem.cast<i16>(mem.offset(p, 4))[0] = write ? i16(4) : i16(1);
    cPoll(p, 1, i32.wrap((ns + 999999) / 1000000)) > 0
}

// setNonBlocking makes reads and writes on fd return EAGAIN instead of
// waiting.
fn setNonBlocking(int fd) unsafe {
    let fl = cFcntl(i32.wrap(fd), 3, 0); // F_GETFL
    cFcntl(i32.wrap(fd), 4, fl | i32(O_NONBLOCK)); // F_SETFL
}

// wouldBlock reports whether the last failed call on this thread failed
// because it would have had to wait (EAGAIN, EWOULDBLOCK, EINTR).
fn wouldBlock() : bool unsafe {
    let e = int(core.errnoPtr()[0]);
    e == EAGAIN || e == EINTR
}

// waitHandle is readable on Linux and macOS, where handles are descriptors.
async fn waitHandle(int h, Duration timeout = 0.s) : void ! PollError unsafe { await wait(h, false, timeout) }
