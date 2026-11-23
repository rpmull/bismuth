// single on Linux and macOS: an flock(2) lock file and a Unix socket.

import std.io.fs;
import std.net;

@cname("open") extern c fn c_open(*u8 path, i32 flags, ...) : i32;
@cname("close") extern c fn c_close(i32 fd) : i32;
@cname("flock") extern c fn c_flock(i32 fd, i32 op) : i32;
@cname("getuid") extern c fn c_getuid() : u32;

const O_RDWR = 2;
const LOCK_EX = 2;
const LOCK_NB = 4;
const SOCK_PATH_MAX = 100;      // sun_path is 108 bytes on Linux, 104 on macOS

struct SysState {
    i32 lockFd;
    str sock;
    net.Listener listener;
    bool released;
}

// paths are the lock file's and the socket's.
fn paths(view str appId) : (str, str) {
    let dir = os.env(RUNTIME_ENV) ?? "";
    if dir.startsWith("/") && fs.isDirPath(dir) {
        let base = dir.endsWith("/") ? dir.sub(0, dir.len() - 1) : dir;
        let sock = "{base}/{appId}.sock";
        if sock.len() <= SOCK_PATH_MAX { return ("{base}/{appId}.lock", sock); }
    }
    let uid = unsafe { int(c_getuid()) };
    ("/tmp/{appId}-{uid}.lock", "/tmp/{appId}-{uid}.sock")
}

fn sysAcquire(view str appId, Chan<Message> ch) : *SysState? ! SingleError unsafe {
    let (lock, sock) = paths(appId);
    let fd = c_open(lock.cstr(), i32(O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW), 384);   // 0600
    if fd < 0 { return SingleError.Io("cannot open {lock} (error {fs.errnoValue()})"); }
    if c_flock(fd, i32(LOCK_EX | LOCK_NB)) != 0 {
        let e = int(fs.errnoValue());
        c_close(fd);
        if e == EWOULDBLOCK { return null; }
        return SingleError.Io("cannot lock {lock} (error {e})");
    }
    // ours: whatever socket is there was left by an instance that is gone
    let l = match net.unixListenFresh(sock) {
        Ok(l) => l,
        Err(e) => {
            c_close(fd);
            return SingleError.Io("{sock}: {e}");
        },
    };
    fs.chmod(sock, 384).or({});
    let st = mem.alloc<SysState>(1);
    mem.write(st, 0, SysState { lockFd: fd, sock: sock, listener: l, released: false });
    let t = spawn serve(l, ch.sender());
    t.detach();
    st
}

// serve takes the later launches' frames until the listener is closed.
async fn serve(net.Listener l, Sender<Message> out) {
    loop {
        let s = match await l.accept() {
            Ok(s) => s,
            Err(e) => {
                if e == net.NetError.Timeout { continue; }
                break;
            },
        };
        let m = await receive(s);
        s.close();
        if m != null { out.send(m); }
    }
}

async fn receive(net.Stream s) : Message? {
    s.setReadTimeout(5.s);
    s.setWriteTimeout(5.s);
    let head = (await s.readExact(8)).or(List<u8>());
    let n = frameLength(head);
    if n == null { return null; }
    let body = (await s.readExact(n)).or(List<u8>());
    if body.len() != n { return null; }
    let m = parseMessage(bytesText(body));
    if m == null { return null; }
    let List<u8> ack = [1];
    (await s.writeAll(ack)).or({});
    m
}

fn sysSend(view str appId, List<u8> data, Duration timeout) : void ! SingleError {
    let (lock, sock) = paths(appId);
    let deadline = time.unixMillis() + timeout.nanos / 1000000;
    loop {
        // the primary may hold the lock and not listen yet: try again
        match await net.unixConnect(sock, 1.s) {
            Ok(s) => {
                let r = await deliver(s, data, timeout);
                s.close();
                return r;
            },
            Err(e) => {
                if time.unixMillis() >= deadline { return SingleError.NoAnswer("{sock}: {e}"); }
                if !sleep(50.ms) { return SingleError.NoAnswer("cancelled"); }
            },
        }
    }
}

async fn deliver(net.Stream s, List<u8> data, Duration timeout) : void ! SingleError {
    s.setReadTimeout(timeout);
    s.setWriteTimeout(timeout);
    match await s.writeAll(data) {
        Ok => {},
        Err(e) => { return SingleError.NoAnswer("sending: {e}"); },
    }
    match await s.readExact(1) {
        Ok(b) => if b[0] != 1 { return SingleError.NoAnswer("the primary refused the message"); },
        Err(e) => { return SingleError.NoAnswer("waiting for the primary: {e}"); },
    }
}

fn sysRelease(*SysState st) unsafe {
    if st[0].released { return; }
    st[0].released = true;
    st[0].listener.close();
    fs.remove(st[0].sock).or({});
    c_close(st[0].lockFd);
}
