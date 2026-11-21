// std.io.poll: waiting for any file descriptor (or, on Windows, socket or
// waitable handle) to become ready, for devices and APIs that std has no
// type for: a TUN device, inotify, a serial port, a pipe from C code
// (mio's role under Tokio). In a task the wait parks the task in the
// scheduler's poller; elsewhere it blocks the thread in poll().
//
//   poll.setNonBlocking(fd);
//   loop {
//       let n = read(fd, buf, size);        // EAGAIN: nothing yet
//       if n < 0 && poll.wouldBlock() { await poll.readable(fd)?; continue; }
//       ...
//   }
//   poll.forget(fd);                        // before closing it
//
// On Linux and macOS readable and writable take any descriptor poll()
// accepts. On Windows they take sockets; waitHandle takes event, process,
// thread and other waitable handles (a Wintun read event, for one).

enum PollError {
    Timeout,
    Cancelled,
    Closed,     // forget() was called on it while waiting
    Failed(str),
}

fn wakeErr(int r) : void ! PollError {
    if r == core.WAKE_OK { return; }
    if r == core.WAKE_TIMEOUT { return PollError.Timeout; }
    if r == core.WAKE_CANCEL { return PollError.Cancelled; }
    PollError.Closed
}

fn deadlineOf(Duration d) : int { d.nanos > 0 ? core.nowNanos() + d.nanos : 0 }

// readable waits until fd can be read without blocking (or has hit end of
// file or an error), at most timeout (0.s: no limit).
async fn readable(int fd, Duration timeout = 0.s) : void ! PollError unsafe {
    await wait(fd, false, timeout)
}

// writable waits until fd can be written without blocking.
async fn writable(int fd, Duration timeout = 0.s) : void ! PollError unsafe {
    await wait(fd, true, timeout)
}

async fn wait(int fd, bool write, Duration timeout) : void ! PollError unsafe {
    let deadline = deadlineOf(timeout);
    if core.inTask() {
        let r = core.waitIo(fd, write, deadline);
        if r >= 0 { return wakeErr(r); }
    }
    // not a task, or a descriptor the poller cannot take: poll in slices
    // so cancellation is noticed
    loop {
        if core.taskCancelled() { return PollError.Cancelled; }
        var slice = 50000000;
        if deadline != 0 {
            let left = deadline - core.nowNanos();
            if left <= 0 { return PollError.Timeout; }
            if left < slice { slice = left; }
        }
        if pollOnce(fd, write, slice) { return; }
    }
}

// forget tells the poller fd is about to be closed; tasks waiting on it
// wake with PollError.Closed. Call it before closing a descriptor that a
// task may have waited on.
fn forget(int fd) unsafe { core.pollClose(fd); }
