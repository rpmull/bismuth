// The transport on Linux: AF_UNIX stream sockets (paths and abstract
// names), with descriptors passed as SCM_RIGHTS control messages through
// sendmsg and recvmsg. The socket is non-blocking; dbus.bi waits on it
// with net.waitFd.

@cname("socket") extern c fn c_socket(i32 domain, i32 kind, i32 proto) : i32;
@cname("connect") extern c fn c_connect(i32 fd, *u8 addr, u32 len) : i32;
@cname("sendmsg") extern c fn c_sendmsg(i32 fd, *u8 msg, i32 flags) : int;
@cname("recvmsg") extern c fn c_recvmsg(i32 fd, *u8 msg, i32 flags) : int;
@cname("close") extern c fn c_close(i32 fd) : i32;
@cname("fcntl") extern c fn c_fcntl(i32 fd, i32 cmd, ...) : i32;
@cname("getuid") extern c fn c_getuid() : u32;
@cname("strerror") extern c fn c_strerror(i32 e) : *u8;

const AF_UNIX = 1;
const SOCK_STREAM = 1;
const SOCK_CLOEXEC = 524288;
const SOL_SOCKET = 1;
const SCM_RIGHTS = 1;
const MSG_NOSIGNAL = 16384;
const MSG_CTRUNC = 8;
const MSG_CMSG_CLOEXEC = 1073741824;
const O_NONBLOCK = 2048;
const EINTR = 4;
const EAGAIN = 11;
const EPIPE = 32;
const ECONNRESET = 104;
const SUN_PATH = 108;      // sizeof(sockaddr_un.sun_path)

fn errno() : int unsafe { int(core.errnoPtr()[0]) }

fn errText(int e) : str unsafe {
    let m = c_strerror(i32.wrap(e));
    core.strFromBytes(m, core.strlen(m))
}

fn sysUid() : int unsafe { int(c_getuid()) }

fn sysCloseFd(i32 fd) unsafe {
    if fd >= 0 { c_close(fd); }
}

// sysConnectUnix connects a non-blocking stream socket to the socket file
// at path, or to the abstract socket name (no file) when abstract.
fn sysConnectUnix(view str path, bool abstract) : i32 ! DbusError unsafe {
    let off = abstract ? 3 : 2;
    if path.len == 0 || path.len > SUN_PATH - 1 {
        return DbusError.Address("socket path '{path}' is empty or too long");
    }
    let fd = c_socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if fd < 0 { return DbusError.Io("socket: {errText(errno())}"); }
    var [14]u64 sa; // struct sockaddr_un: u16 family, 108 bytes of path
    let p = mem.cast<u8>(mem.addr(sa));
    core.memset(p, 0, 112);
    mem.cast<u16>(p)[0] = u16(AF_UNIX);
    core.memcpy(mem.offset(p, off), path.cstr(), path.len);
    let len = abstract ? off + path.len : off + path.len + 1;
    loop {
        if c_connect(fd, p, u32.wrap(len)) == 0 { break; }
        let e = errno();
        if e == EINTR { continue; }
        c_close(fd);
        let what = abstract ? "abstract socket @{path}" : path;
        return DbusError.Io("connect to {what}: {errText(e)}");
    }
    let fl = c_fcntl(fd, 3);
    c_fcntl(fd, 4, fl | O_NONBLOCK);
    fd
}

// sysSend sends up to n bytes at p, with nfds descriptors at fds as an
// SCM_RIGHTS message. It returns the count sent, -1 when the socket
// would block, -2 when the peer is gone and -3 on another error (errno).
fn sysSend(i32 fd, *u8 p, int n, *i32 fds, int nfds) : int unsafe {
    var [2]u64 iov;
    iov[0] = u64.wrap(core.bitcast<int>(p));
    iov[1] = u64.wrap(n);
    var [7]u64 msg; // struct msghdr
    let mp = mem.cast<u8>(mem.addr(msg));
    core.memset(mp, 0, 56);
    msg[2] = u64.wrap(core.bitcast<int>(mem.addr(iov)));
    msg[3] = 1;
    var [130]u64 ctl;
    if nfds > 0 {
        // one cmsghdr: u64 cmsg_len, i32 level, i32 type, then the fds
        let cp = mem.cast<u8>(mem.addr(ctl));
        let clen = 16 + 4 * nfds;
        ctl[0] = u64.wrap(clen);
        mem.cast<i32>(cp)[2] = i32(SOL_SOCKET);
        mem.cast<i32>(cp)[3] = i32(SCM_RIGHTS);
        core.memcpy(mem.offset(cp, 16), mem.cast<u8>(fds), 4 * nfds);
        msg[4] = u64.wrap(core.bitcast<int>(cp));
        msg[5] = u64.wrap((clen + 7) & -8);
    }
    loop {
        let r = c_sendmsg(fd, mp, MSG_NOSIGNAL);
        if r >= 0 { return r; }
        let e = errno();
        if e == EINTR { continue; }
        if e == EAGAIN { return -1; }
        if e == EPIPE || e == ECONNRESET { return -2; }
        return -3;
    }
}

// sysRecv reads up to n bytes into p and appends the descriptors that
// came with them to fds. It returns the count read, 0 at the end, -1
// when nothing is there yet, -2 on an error (errno) and -3 when the
// kernel had to drop descriptors.
fn sysRecv(i32 fd, *u8 p, int n, ref List<i32> fds) : int unsafe {
    var [2]u64 iov;
    iov[0] = u64.wrap(core.bitcast<int>(p));
    iov[1] = u64.wrap(n);
    var [7]u64 msg;
    let mp = mem.cast<u8>(mem.addr(msg));
    var [130]u64 ctl; // room for MAX_FDS descriptors
    let cp = mem.cast<u8>(mem.addr(ctl));
    loop {
        core.memset(mp, 0, 56);
        msg[2] = u64.wrap(core.bitcast<int>(mem.addr(iov)));
        msg[3] = 1;
        msg[4] = u64.wrap(core.bitcast<int>(cp));
        msg[5] = 1040;
        let r = c_recvmsg(fd, mp, MSG_CMSG_CLOEXEC);
        if r < 0 {
            let e = errno();
            if e == EINTR { continue; }
            if e == EAGAIN { return -1; }
            if e == ECONNRESET { return 0; }
            return -2;
        }
        let clen = int(msg[5]);
        var off = 0;
        while off + 16 <= clen {
            let len = int(mem.cast<u64>(mem.offset(cp, off))[0]);
            if len < 16 { break; }
            let level = mem.cast<i32>(mem.offset(cp, off + 8))[0];
            let kind = mem.cast<i32>(mem.offset(cp, off + 12))[0];
            if level == SOL_SOCKET && kind == SCM_RIGHTS {
                let k = (len - 16) / 4;
                let fp = mem.cast<i32>(mem.offset(cp, off + 16));
                var i = 0;
                while i < k {
                    ref fds.push(fp[i]);
                    i += 1;
                }
            }
            off += (len + 7) & -8;
        }
        let flags = mem.cast<i32>(mem.offset(mp, 48))[0];
        if (flags & MSG_CTRUNC) != 0 { return -3; }
        return r;
    }
}

// sysCanPassFds says whether this transport passes descriptors.
fn sysCanPassFds() : bool { true }
