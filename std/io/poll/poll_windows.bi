// Readiness on Windows: WSAPoll for sockets outside a task, and thread
// pool waits for other handles.

@link("ws2_32") extern c fn WSAPoll(*u8 fds, u32 n, i32 timeout) : i32;
@link("ws2_32") extern c fn WSAGetLastError() : i32;
@link("ws2_32") extern c fn ioctlsocket(u64 s, i32 cmd, *u32 arg) : i32;
@link("kernel32") extern c fn RegisterWaitForSingleObject(**u8 wait, *u8 h, *u8 callback, *u8 ctx, u32 ms, u32 flags) : i32;
@link("kernel32") extern c fn UnregisterWaitEx(*u8 wait, *u8 done) : i32;
@link("kernel32") extern c fn WaitForSingleObject(*u8 h, u32 ms) : u32;

fn pollOnce(int fd, bool write, int ns) : bool unsafe {
    // WSAPOLLFD: SOCKET fd, i16 events, i16 revents; POLLRDNORM 256, POLLWRNORM 16
    var [2]int pfd;
    let p = mem.cast<u8>(mem.addr(pfd));
    mem.cast<int>(p)[0] = fd;
    mem.cast<i16>(mem.offset(p, 8))[0] = write ? i16(16) : i16(256);
    WSAPoll(p, 1, i32.wrap((ns + 999999) / 1000000)) > 0
}

// setNonBlocking makes a socket's calls return WSAEWOULDBLOCK instead of
// waiting.
fn setNonBlocking(int fd) unsafe {
    var u32 on = 1;
    ioctlsocket(u64.wrap(fd), -2147195266, mem.addr(on)); // FIONBIO
}

// wouldBlock reports whether the last failed socket call on this thread
// would have had to wait (WSAEWOULDBLOCK).
fn wouldBlock() : bool unsafe { WSAGetLastError() == 10035 }

// HandleWait is a task waiting for a handle through the thread pool.
struct HandleWait {
    int lock;
    WaitQ q;
    int fired;
}

export c fn bicHandleWaitDone(*u8 ctx, u8 timedOut) unsafe {
    let hw = mem.cast<HandleWait>(ctx);
    core.spinLock(mem.addr(hw[0].lock));
    hw[0].fired = 1;
    waitqWakeAll(mem.addr(hw[0].q), core.WAKE_OK);
    core.spinUnlock(mem.addr(hw[0].lock));
}

// waitHandle waits until h (an event, process, thread, waitable timer...)
// is signaled, at most timeout (0.s: no limit).
async fn waitHandle(int h, Duration timeout = 0.s) : void ! PollError unsafe {
    let handle = core.bitsPtr(h);
    if !core.inTask() {
        var ms = 4294967295;
        if timeout.nanos > 0 { ms = (timeout.nanos + 999999) / 1000000; }
        let r = WaitForSingleObject(handle, u32.wrap(ms));
        if r == 0 { return; }
        if r == 258 { return PollError.Timeout; }
        return PollError.Failed("WaitForSingleObject failed");
    }
    let hw = mem.cast<HandleWait>(calloc(1, mem.size<HandleWait>()));
    var *u8 wh = mem.null<u8>();
    // WT_EXECUTEONLYONCE | WT_EXECUTEINWAITTHREAD
    if RegisterWaitForSingleObject(mem.addr(wh), handle, core.fnAddr(bicHandleWaitDone), mem.cast<u8>(hw), 4294967295, 12) == 0 {
        free(mem.cast<u8>(hw));
        return PollError.Failed("RegisterWaitForSingleObject failed");
    }
    let deadline = deadlineOf(timeout);
    core.spinLock(mem.addr(hw[0].lock));
    var r = core.WAKE_OK;
    if hw[0].fired == 0 {
        var Parker p;
        var Waiter w;
        w.p = mem.addr(p);
        parkerInit(mem.addr(p));
        waitqPush(mem.addr(hw[0].q), mem.addr(w));
        r = parkerWait(mem.addr(p), mem.addr(hw[0].lock), deadline, true);
        if w.linked != 0 {
            core.spinLock(mem.addr(hw[0].lock));
            waitqRemove(mem.addr(hw[0].q), mem.addr(w));
            core.spinUnlock(mem.addr(hw[0].lock));
        }
        parkerDone(mem.addr(p));
    } else {
        core.spinUnlock(mem.addr(hw[0].lock));
    }
    // waits for a callback in progress, so hw can be freed
    UnregisterWaitEx(wh, core.bitsPtr(-1));
    free(mem.cast<u8>(hw));
    wakeErr(r)
}
