// Unix domain sockets: streams between processes on one machine, named by
// a path in the file system (Tokio's UnixStream and UnixListener). They
// are ordinary Streams and Listeners once made. On Linux, a path starting
// with @ is in the abstract namespace (no file). Windows 10 (1803) and
// later have them too.

// unixAddr is the sockaddr_un for path.
fn unixAddr(str path) : Addr ! NetError unsafe {
    if path.isEmpty() { return NetError.Io("empty unix socket path"); }
    if path.len() >= UNIX_PATH_MAX { return NetError.Io("unix socket path too long: {path}"); }
    var a = emptyAddr();
    a.family = i32(AF_UNIX);
    a.kind = i32(SOCK_STREAM);
    a.proto = 0;
    var off = 2;
    if UNIX_LEN_BYTE {
        a.bytes[0] = u8.wrap(2 + path.len());
        a.bytes[1] = u8(AF_UNIX);
    } else {
        a.bytes[0] = u8(AF_UNIX);
        a.bytes[1] = 0;
    }
    var i = 0;
    while i < path.len() {
        a.bytes[off + i] = path.byteAt(i);
        i += 1;
    }
    if path.byteAt(0) == u8(64) && UNIX_ABSTRACT {
        // Linux's abstract namespace: a leading NUL, and the exact length
        a.bytes[off] = 0;
        a.len = u32.wrap(off + path.len());
    } else {
        a.len = u32.wrap(off + path.len() + 1);
    }
    a
}

// unixConnect connects to the Unix domain socket at path. While the
// listener's backlog is full it waits for room, for at most timeout (0.s:
// no limit).
async fn unixConnect(str path, Duration timeout = 10.s) : Stream ! NetError unsafe {
    let a = unixAddr(path)?;
    let deadline = timeout.nanos > 0 ? core.nowNanos() + timeout.nanos : 0;
    let fd = c_socket(a.family, a.kind, 0);
    if fd < 0 { return NetError.Io("socket failed"); }
    sockInit(fd);
    setNonBlocking(fd);
    var pause = 0;
    while c_connect(fd, mem.cast<u8>(mem.addr(a.bytes)), a.len) != 0 {
        let e = sockErr();
        if errBacklogFull(e) {
            // nothing is in progress and no poller reports room: dial again
            match backOff(ref pause, deadline) {
                Ok(v) => { continue; },
                Err(err) => {
                    c_close(fd);
                    return err;
                },
            }
        }
        if !errInProgress(e) {
            c_close(fd);
            return NetError.Refused(path);
        }
        let soErr = match waitConnected(fd, deadline) {
            Ok(v) => v,
            Err(err) => {
                c_close(fd);
                return err;
            },
        };
        if soErr != 0 {
            c_close(fd);
            return NetError.Refused(path);
        }
        break;
    }
    streamOf(fd, a.family)
}

// unixListen listens on a Unix domain socket at path, which must not
// exist yet (remove a stale one first; see unixListenFresh).
fn unixListen(str path, int backlog = 128) : Listener ! NetError unsafe {
    let a = unixAddr(path)?;
    let fd = c_socket(a.family, a.kind, 0);
    if fd < 0 { return NetError.Io("socket failed"); }
    sockInit(fd);
    if c_bind(fd, mem.cast<u8>(mem.addr(a.bytes)), a.len) != 0 || c_listen(fd, i32.wrap(backlog)) != 0 {
        let e = sockErr();
        c_close(fd);
        return NetError.Io("cannot listen on {path} (error {e})");
    }
    setNonBlocking(fd);
    Listener { b: boxNew(fd, a.family, false) }
}

// unixListenFresh is unixListen after removing whatever is at path (a
// socket left by an earlier run).
fn unixListenFresh(str path, int backlog = 128) : Listener ! NetError unsafe {
    if path.byteAt(0) != u8(64) { unlinkPath(path); }
    unixListen(path, backlog)
}
