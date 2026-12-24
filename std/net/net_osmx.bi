// Socket layer on OSMX. Every socket is one of init's descriptors
// (VFS_SOCKET): a small number, inherited, dup'd, closed and waited on
// (VFS_POLL) as any of init's descriptors is. An AF_UNIX socket is read and
// written through init, like a pipe. An AF_INET one is moved by netd, the
// socket provider init hands it to: its data lies in a segment of memory
// shared with netd (OSMX's lib/sockring.bi), a page of control words then
// two rings, rx from netd and tx to it, which send and recv here copy in
// and out of themselves. They go through init (VFS_READ, VFS_WRITE) only
// when a ring is empty or full, and init then waits for netd, or says
// EAGAIN to a non-blocking socket. Programs built before this called
// netd's own sockets (NET_SOCK_*), which netd still serves.
@cname("__bi_cpu_syscall") unsafe extern c fn osmNetSyscall(*u64 regs);

const POLLFD_SIZE = 8;
const POLLIN = 1;
const POLLOUT = 4;

const SO_SNDBUF = 7;
const SO_RCVBUF = 8;
const SOL_SOCKET = 1;
const SO_REUSEADDR = 2;
const MSG_NOSIGNAL = 16384;
const AI_ADDR_OFF = 24;
const AF_INET6 = 10;
const SO_ERROR = 4;
const SO_BROADCAST = 6;
const SO_KEEPALIVE = 9;
const IPV6_V6ONLY = 26;
const EAGAIN = 11;
const EINTR = 4;
const EINPROGRESS = 115;

const ERR_PERM = 1;
const ERR_ACCES = 13;
const ERR_AFNOSUPPORT = 97;
const ERR_ADDRINUSE = 98;
const ERR_ADDRNOTAVAIL = 99;
const ERR_NETDOWN = 100;
const ERR_NETUNREACH = 101;
const ERR_CONNRESET = 104;
const ERR_TIMEDOUT = 110;
const ERR_CONNREFUSED = 111;
const ERR_HOSTDOWN = 112;
const ERR_HOSTUNREACH = 113;
const O_NONBLOCK = 2048;
const SA_FAMILY_BYTE = false;

const SO_REUSEPORT = 15;
const SO_LINGER = 13;
const SO_BINDTODEVICE = 25;
const TCP_KEEPIDLE = 4;
const TCP_KEEPINTVL = 5;
const TCP_KEEPCNT = 6;
const IP_TTL = 2;
const IPV6_UNICAST_HOPS = 16;

// OSMX kernel / netd constants
const OSM_NET_SYS_CALL = 2;
const OSM_NET_SYS_YIELD = 7;
const OSM_NET_SLOT_PROC = 2;
const OSM_NET_PROC_LOOKUP = 14;
const OSM_NET_PROC_SLEEP = 16;
const OSM_NET_BYTES_AT = 64;
const OSM_NET_BYTES_MAX = 3776;
const OSM_NET_RECV_SLOT_OFF = 3992;
const OSM_NET_USER_SLOT_EP = 14400; // dedicated slot for "net" service cap

const OSM_NET_RESOLVE = 4;
const ERR_MSGSIZE = 90;
const ERR_NOSYS = 38;

// AF_INET sockets, in the segment SOCK_RING lends (lib/sockring.bi there)
const OSM_FD_MAX = 256;           // init's descriptors a process may have
const OSM_SOCK_RING = 14;         // fd -> 0, the segment's shm id, the slot that wakes netd
const OSM_SLOT_PAGER = 6;
const OSM_PROC_SHM_MAP = 20;      // shm id -> 0, address
const OSM_PROC_GETPID = 5;
const OSM_NET_SYS_SEND = 0;
const OSM_RING_HDR = 64;          // lib/ring.bi: +8 cap, +16 head, +24 tail, +32 closed
const OSM_RING_SKIP = 0xffffffff; // a frame's length: the rest of the ring is skipped
const OSM_SR_MAGIC = 0x474e49524b434f53;
const OSM_SR_RX = 4096;           // rx's ring, netd to us
const OSM_SR_TX = 65536;          // tx's ring, us to netd
const OSM_SR_DGRAM_MAX = 8192;
const OSM_C_TYPE = 16;
const OSM_C_FLAGS = 24;
const OSM_C_KICK = 48;            // 1: netd waits for tx
const OSM_C_ROOM = 56;            // 1: netd waits for room in rx
const OSM_C_PADDR = 88;           // a datagram socket's peer (big-endian), and port
const OSM_C_PPORT = 96;
const OSM_C_RXLOCK = 104;         // the readers' lock: the taker's pid
const OSM_C_TXLOCK = 112;         // the writers'
const OSM_F_CONNECTED = 1;
const OSM_F_EOF = 2;
const OSM_F_ERR = 4;
const OSM_F_NOTX = 16;
const OSM_SOCK_DGRAM = 2;
// how many times a send or recv looks at its ring again (yielding) before
// it asks init, which waits or says EAGAIN: what netd moves next usually
// comes that soon
const OSM_SPIN = 32;
const ERR_OPNOTSUPP = 95;
const ERR_DESTADDRREQ = 89;

// What this process knows of its descriptors as sockets: fam 0 not yet
// asked, 1 not AF_INET, 2 AF_INET, then where its segment is mapped (0:
// not yet) and the segment's id, as of the descriptor number's turn
// (core.osmFdTurns): a close anywhere in std, or std.os.osmx's forgetFd
// after one outside it, turns it and the entry goes (osmFresh).
struct OsmNetState {
    int lock;
    int ep;                // the "net" service, for names (OSM_NET_RESOLVE)
    int pid;
    int kick;              // the slot whose signal wakes netd (to look at every socket)
    [256]int fam;
    [256]int base;
    [256]int shm;
    [256]int turn;
    // each socket's own kick slot (SOCK_RING's word 3: netd looks only at
    // that socket's bucket), 0 from an init that gives none (kick then)
    [256]int kicks;
}

fn osmNetSt() : *OsmNetState unsafe { core.static<OsmNetState>("net.osmx.state") }

fn osmNetLock() unsafe {
    let w = mem.addr(osmNetSt()[0].lock);
    loop {
        if core.atomicCas(w, 0, 1) { return; }
        var [11]u64 r = [u64(0); 11];
        r[0] = u64(OSM_NET_SYS_YIELD);
        osmNetSyscall(mem.addr(r[0]));
    }
}

fn osmNetUnlock() unsafe { core.atomicStore(mem.addr(osmNetSt()[0].lock), 0); }

// the thread's IPC buffer, which std's runtime keeps (no system call)
fn osmNetIpcBuf() : int unsafe { core.osmIpcBufAddr() }

fn osmNetPutBytes(*u8 src, int n) : int unsafe {
    let buf = osmNetIpcBuf();
    let dst = core.bitcast<*u8>(buf + OSM_NET_BYTES_AT);
    if n > 0 { core.memcpy(dst, src, n); }
    let words = (n + 7) / 8;
    var i = n;
    while i < words * 8 { dst[i] = u8(0); i += 1; }
    8 + words
}

fn osmNetCall(int slot, int label, view [8]int w, int nWords, ref [8]int outMr) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(OSM_NET_SYS_CALL);
    r[1] = u64.wrap(slot);
    r[2] = u64.wrap((label << 16) | (nWords & 4095));
    for i in 0..8 { r[3 + i] = u64.wrap(w[i]); }
    osmNetSyscall(mem.addr(r[0]));
    for i in 0..8 { outMr[i] = core.bitcast<int>(r[3 + i]); }
    let st = core.bitcast<int>(r[0]);
    if st != 0 { return -38; }
    outMr[0]
}

fn osmNetEp() : int unsafe {
    let st = osmNetSt();
    let cur = core.atomicLoad(mem.addr(st[0].ep));
    if cur > 0 { return cur; }
    osmNetLock();
    let again = st[0].ep;
    if again > 0 { osmNetUnlock(); return again; }
    let buf = osmNetIpcBuf();
    mem.cast<int>(core.bitcast<*u8>(buf + OSM_NET_RECV_SLOT_OFF))[0] = OSM_NET_USER_SLOT_EP;
    let nm = "net";
    let len = osmNetPutBytes(nm.cstr(), nm.len());
    var [8]int w = [0; 8];
    var [8]int mr = [0; 8];
    let rc = osmNetCall(OSM_NET_SLOT_PROC, OSM_NET_PROC_LOOKUP, w, len, ref mr);
    mem.cast<int>(core.bitcast<*u8>(buf + OSM_NET_RECV_SLOT_OFF))[0] = 0;
    if rc == 0 {
        st[0].ep = OSM_NET_USER_SLOT_EP;
        osmNetUnlock();
        return OSM_NET_USER_SLOT_EP;
    }
    osmNetUnlock();
    -1
}

fn osmNetForget(int ep) unsafe {
    let st = osmNetSt();
    let _ = core.atomicCas(mem.addr(st[0].ep), ep, 0);
}

fn osmSetErr(int e) : i32 unsafe {
    core.errnoPtr()[0] = i32.wrap(e);
    i32(-1)
}

// ---------------------------------------------------------------- init's sockets

const OSM_SLOT_VFS = 5;
const OSM_VFS_CLOSE = 2;
const OSM_VFS_READ = 3;
const OSM_VFS_WRITE = 4;
const OSM_VFS_IOCTL = 16;
const OSM_VFS_SOCKET = 33;
const OSM_SOCK_OPEN = 1;
const OSM_SOCK_BIND = 3;
const OSM_SOCK_LISTEN = 4;
const OSM_SOCK_ACCEPT = 5;
const OSM_SOCK_CONNECT = 6;
const OSM_SOCK_SHUTDOWN = 7;
const OSM_SOCK_NAME = 8;
const OSM_SOCK_SETOPT = 9;
const OSM_SOCK_GETOPT = 10;
const OSM_SOCK_SENDTO = 12;
const OSM_SOCK_RECVFROM = 13;
const OSM_IO_CHUNK = 3584;        // what one VFS_READ or VFS_WRITE moves
const OSM_UNIX_NAME_MAX = 108;
const OSM_DGRAM_MAX = 3072;       // init's SOCK_DGRAM_MAX
const OSM_TIOC_SET_NONBLOCK = 5;
const ERR_AGAIN = 11;

// osmIsInit: fd may be one of init's descriptors (every socket is)
fn osmIsInit(i32 fd) : bool { int(fd) >= 0 }

// osmInitRc: init's answer as C's: the value, or -1 with errno
fn osmInitRc(int rc) : int unsafe {
    if rc < 0 {
        core.errnoPtr()[0] = i32.wrap(-rc);
        return -1;
    }
    rc
}

fn osmVfs(int label, view [8]int w, int nWords) : int unsafe {
    var [8]int mr = [0; 8];
    osmNetCall(OSM_SLOT_VFS, label, w, nWords, ref mr)
}

fn osmSockOp(int op, int fd, int a, int b, int c) : int unsafe {
    var [8]int w = [0; 8];
    w[0] = op;
    w[1] = fd;
    w[2] = a;
    w[3] = b;
    w[4] = c;
    osmVfs(OSM_VFS_SOCKET, w, 5)
}

// osmUnixName: the path in sockaddr_un addr (len bytes), or null when addr
// isn't AF_UNIX
fn osmUnixName(*u8 addr, u32 len) : str? unsafe {
    if mem.isNull(addr) || int(len) < 2 || int(mem.cast<u16>(addr)[0]) != 1 { return null; }
    var n = 0;
    let max = int(len) - 2 < OSM_UNIX_NAME_MAX ? int(len) - 2 : OSM_UNIX_NAME_MAX;
    while n < max && addr[2 + n] != u8(0) { n += 1; }
    core.strFromBytes(mem.offset(addr, 2), n)
}

// osmPutUnix: the n name bytes at src as sockaddr_un into addr, as much as
// *len allows; *len becomes the whole name's length
fn osmPutUnix(*u8 addr, *u32 len, *u8 src, int n) unsafe {
    if mem.isNull(addr) || mem.isNull(mem.cast<u8>(len)) { return; }
    let cap = int(len[0]);
    var full = [u8(1), u8(0)];
    var i = 0;
    while i < 2 && i < cap {
        addr[i] = full[i];
        i += 1;
    }
    var k = 0;
    while k < n && 2 + k < cap {
        addr[2 + k] = src[k];
        k += 1;
    }
    if 2 + n < cap { addr[2 + n] = u8(0); }
    len[0] = u32.wrap(n > 0 ? 2 + n + 1 : 2);
}

// osmInitNamed: a socket call that carries a name (bind, connect)
fn osmInitNamed(int op, i32 fd, *u8 addr, u32 len) : i32 unsafe {
    let name = osmUnixName(addr, len);
    if name == null { return osmSetErr(ERR_AFNOSUPPORT); }
    let words = osmNetPutBytes(name.cstr(), name.len());
    var [8]int w = [0; 8];
    w[0] = op;
    w[1] = int(fd);
    i32.wrap(osmInitRc(osmVfs(OSM_VFS_SOCKET, w, words)))
}

fn osmInitNonBlock(i32 fd, bool on) unsafe {
    var [8]int w = [0; 8];
    w[0] = int(fd);
    w[1] = OSM_TIOC_SET_NONBLOCK;
    w[2] = on ? 1 : 0;
    let _ = osmVfs(OSM_VFS_IOCTL, w, 3);
}

fn osmInitConnect(i32 fd, *u8 addr, u32 len) : i32 unsafe {
    let r = osmInitNamed(OSM_SOCK_CONNECT, fd, addr, len);
    if r == i32(0) || sockErr() != ERR_AGAIN { return r; }
    // the listener's backlog is full: on Linux that is EAGAIN, which std
    // takes for a connection in progress. Wait for room instead, as a
    // blocking connect does (init answers once there is).
    osmInitNonBlock(fd, false);
    let r2 = osmInitNamed(OSM_SOCK_CONNECT, fd, addr, len);
    let e = sockErr();
    osmInitNonBlock(fd, true);
    core.errnoPtr()[0] = i32.wrap(e);
    r2
}

fn osmInitAccept(i32 fd, *u8 addr, *u32 len) : i32 unsafe {
    var [8]int w = [0; 8];
    w[0] = OSM_SOCK_ACCEPT;
    w[1] = int(fd);
    var [8]int mr = [0; 8];
    let rc = osmNetCall(OSM_SLOT_VFS, OSM_VFS_SOCKET, w, 3, ref mr);
    if rc < 0 { return i32.wrap(osmInitRc(rc)); }
    let nl = mr[1] < 0 ? 0 : (mr[1] > OSM_UNIX_NAME_MAX ? OSM_UNIX_NAME_MAX : mr[1]);
    osmPutUnix(addr, len, core.bitcast<*u8>(osmNetIpcBuf() + OSM_NET_BYTES_AT), nl);
    i32.wrap(rc)
}

// osmInitSend: writes n bytes, a chunk a call, until one is taken short
// (the socket's buffer is full) -> how many went, or -1 and errno
fn osmInitSend(i32 fd, *u8 buf, int n) : int unsafe {
    if n <= 0 { return 0; }
    var done = 0;
    while done < n {
        let chunk = n - done < OSM_IO_CHUNK ? n - done : OSM_IO_CHUNK;
        let words = osmNetPutBytes(mem.offset(buf, done), chunk);
        var [8]int w = [0; 8];
        w[0] = int(fd);
        w[1] = chunk;
        let rc = osmVfs(OSM_VFS_WRITE, w, words);
        if rc < 0 {
            if done > 0 { return done; }
            return osmInitRc(rc);
        }
        done += rc;
        if rc < chunk { break; }
    }
    done
}

fn osmInitRecv(i32 fd, *u8 buf, int n) : int unsafe {
    if n <= 0 { return 0; }
    var [8]int w = [0; 8];
    w[0] = int(fd);
    w[1] = n < OSM_IO_CHUNK ? n : OSM_IO_CHUNK;
    let rc = osmVfs(OSM_VFS_READ, w, 2);
    if rc < 0 { return osmInitRc(rc); }
    if rc > 0 { core.memcpy(buf, core.bitcast<*u8>(osmNetIpcBuf() + OSM_NET_BYTES_AT), rc); }
    rc
}

// osmInitSendTo: one datagram (a stream's bytes) to the socket bound at
// the name in addr
fn osmInitSendTo(i32 fd, *u8 buf, int n, *u8 addr, u32 alen) : int unsafe {
    let name = osmUnixName(addr, alen);
    if name == null { return int(osmSetErr(ERR_AFNOSUPPORT)); }
    let nl = name.len();
    if n + nl > OSM_NET_BYTES_MAX { return int(osmSetErr(ERR_MSGSIZE)); }
    let dst = core.bitcast<*u8>(osmNetIpcBuf() + OSM_NET_BYTES_AT);
    if nl > 0 { core.memcpy(dst, name.cstr(), nl); }
    if n > 0 { core.memcpy(mem.offset(dst, nl), buf, n); }
    let total = nl + n;
    let words = (total + 7) / 8;
    var i = total;
    while i < words * 8 {
        dst[i] = u8(0);
        i += 1;
    }
    var [8]int w = [0; 8];
    w[0] = OSM_SOCK_SENDTO;
    w[1] = int(fd);
    w[2] = n;
    w[3] = nl;
    w[4] = 0;
    osmInitRc(osmVfs(OSM_VFS_SOCKET, w, 8 + words))
}

// osmInitRecvFrom: the next datagram (what a stream has) and the name its
// sender bound
fn osmInitRecvFrom(i32 fd, *u8 buf, int n, *u8 addr, *u32 alen) : int unsafe {
    var [8]int w = [0; 8];
    w[0] = OSM_SOCK_RECVFROM;
    w[1] = int(fd);
    let room = OSM_NET_BYTES_MAX - OSM_UNIX_NAME_MAX;
    w[2] = n < room ? (n < 0 ? 0 : n) : room;
    w[3] = 0;
    var [8]int mr = [0; 8];
    let rc = osmNetCall(OSM_SLOT_VFS, OSM_VFS_SOCKET, w, 4, ref mr);
    if rc < 0 { return osmInitRc(rc); }
    let nl = mr[1] < 0 ? 0 : (mr[1] > OSM_UNIX_NAME_MAX ? OSM_UNIX_NAME_MAX : mr[1]);
    let src = core.bitcast<*u8>(osmNetIpcBuf() + OSM_NET_BYTES_AT);
    if rc > 0 { core.memcpy(buf, mem.offset(src, nl), rc); }
    osmPutUnix(addr, alen, src, nl);
    rc
}

fn osmInitName(i32 fd, bool peer, *u8 addr, *u32 len) : i32 unsafe {
    let rc = osmSockOp(OSM_SOCK_NAME, int(fd), peer ? 1 : 0, 0, 0);
    if rc < 0 { return i32.wrap(osmInitRc(rc)); }
    let nl = rc > OSM_UNIX_NAME_MAX ? OSM_UNIX_NAME_MAX : rc;
    osmPutUnix(addr, len, core.bitcast<*u8>(osmNetIpcBuf() + OSM_NET_BYTES_AT), nl);
    i32(0)
}

// osmInitReadyMask: VFS_POLL's answer for fd now (POLLIN, POLLOUT, the
// rest), without waiting
fn osmInitReadyMask(i32 fd, bool wantWrite) : int unsafe {
    var [2]i32 req = [fd, i32(wantWrite ? POLLOUT : POLLIN)];
    var [1]i32 rev = [i32(0)];
    let rc = core.osmInitPoll(mem.addr(req[0]), 1, 0, mem.addr(rev[0]));
    if rc < 0 { return 16; }
    int(rev[0])
}

fn osmPackIp(u8 a, u8 b, u8 c, u8 d) : int {
    int(a) | (int(b) << 8) | (int(c) << 16) | (int(d) << 24)
}

fn osmReadSaIpv4(*u8 sa, ref int ip, ref int port) : bool unsafe {
    let fam = int(mem.cast<u16>(sa)[0]);
    if fam != 2 { return false; } // AF_INET = 2
    port = (int(sa[2]) << 8) | int(sa[3]);
    ip = osmPackIp(sa[4], sa[5], sa[6], sa[7]);
    true
}

fn osmWriteSaIpv4(*u8 sa, int ip, int port) unsafe {
    core.memset(sa, i32(0), 16);
    mem.cast<u16>(sa)[0] = u16(2);
    sa[2] = u8.wrap((port >> 8) & 255);
    sa[3] = u8.wrap(port & 255);
    sa[4] = u8.wrap(ip & 255);
    sa[5] = u8.wrap((ip >> 8) & 255);
    sa[6] = u8.wrap((ip >> 16) & 255);
    sa[7] = u8.wrap((ip >> 24) & 255);
}

// ---------------------------------------------------------------- AF_INET's rings

fn osmRd(int a) : int unsafe { core.atomicLoad(core.bitcast<*int>(core.bitcast<*u8>(a))) }
fn osmWr(int a, int v) unsafe { core.atomicStore(core.bitcast<*int>(core.bitcast<*u8>(a)), v); }
fn osmCas(int a, int old, int v) : bool unsafe { core.atomicCas(core.bitcast<*int>(core.bitcast<*u8>(a)), old, v) }

fn osmYield() unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(OSM_NET_SYS_YIELD);
    osmNetSyscall(mem.addr(r[0]));
}

fn osmSleepMs(int ms) unsafe {
    var [8]int w = [0; 8];
    w[0] = ms * 1000000;
    var [8]int mr = [0; 8];
    let _ = osmNetCall(OSM_NET_SLOT_PROC, OSM_NET_PROC_SLEEP, w, 1, ref mr);
}

// osmMe: this process's pid, what a ring's lock holds while taken (init
// frees the locks of a process that ended)
fn osmMe() : int unsafe {
    let st = osmNetSt();
    let p = core.atomicLoad(mem.addr(st[0].pid));
    if p > 0 { return p; }
    var [8]int w = [0; 8];
    var [8]int mr = [0; 8];
    let rc = osmNetCall(OSM_NET_SLOT_PROC, OSM_PROC_GETPID, w, 0, ref mr);
    if rc <= 0 { return -1; }
    core.atomicStore(mem.addr(st[0].pid), rc);
    rc
}

fn osmLock(int a) unsafe {
    let me = osmMe();
    loop {
        if osmCas(a, 0, me) { return; }
        osmYield();
    }
}

// osmKick wakes netd for socket fd: after adding to tx when it waits for
// that (C_KICK), or after taking from rx when it waits for room (C_ROOM).
// With the socket's own slot netd steps only that socket's bucket, not
// every socket (ryan/osmx#409).
fn osmKick(int fd, int b, int word) unsafe {
    if osmRd(b + word) == 0 || !osmCas(b + word, 1, 0) { return; }
    let st = osmNetSt();
    var k = fd >= 0 && fd < OSM_FD_MAX ? core.atomicLoad(mem.addr(st[0].kicks[fd])) : 0;
    if k == 0 { k = core.atomicLoad(mem.addr(st[0].kick)); }
    if k == 0 { return; }
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(OSM_NET_SYS_SEND);
    r[1] = u64.wrap(k);
    osmNetSyscall(mem.addr(r[0]));
}

// osmKnow: what fd is from now on (1 not AF_INET, 2 AF_INET), its segment
// not mapped yet: a socket just made or accepted
fn osmKnow(int fd, int fam) unsafe {
    if fd < 0 || fd >= OSM_FD_MAX { return; }
    let st = osmNetSt();
    // a new descriptor: whatever std kept for the number is stale
    core.osmFdTurned(fd);
    osmNetLock();
    st[0].fam[fd] = fam;
    st[0].base[fd] = 0;
    st[0].shm[fd] = 0;
    st[0].kicks[fd] = 0;
    st[0].turn[fd] = core.osmFdTurns(fd);
    osmNetUnlock();
}

fn osmForget(int fd) unsafe { osmKnow(fd, 0); }

// osmFresh: what this process knew of fd goes if the number has turned
// since (closed elsewhere in std, or forgetFd): its segment may be another
// socket's now, or mapped no more
fn osmFresh(int i) unsafe {
    let st = osmNetSt();
    let t = core.osmFdTurns(i);
    if core.atomicLoad(mem.addr(st[0].turn[i])) == t { return; }
    osmNetLock();
    st[0].fam[i] = 0;
    st[0].base[i] = 0;
    st[0].shm[i] = 0;
    st[0].kicks[i] = 0;
    st[0].turn[i] = t;
    osmNetUnlock();
}

// osmInetBase: where this process maps AF_INET socket fd's segment, asking
// init for it the first time; 0 when fd isn't one, or the segment couldn't
// be mapped (its calls then go through init)
fn osmInetBase(i32 fd) : int unsafe {
    let i = int(fd);
    if i < 0 || i >= OSM_FD_MAX { return 0; }
    osmFresh(i);
    let st = osmNetSt();
    let fam = core.atomicLoad(mem.addr(st[0].fam[i]));
    if fam == 1 { return 0; }
    let known = core.atomicLoad(mem.addr(st[0].base[i]));
    if known != 0 { return known; }
    var [8]int w = [0; 8];
    w[0] = OSM_SOCK_RING;
    w[1] = i;
    var [8]int mr = [0; 8];
    let rc = osmNetCall(OSM_SLOT_VFS, OSM_VFS_SOCKET, w, 2, ref mr);
    if rc < 0 {
        // another family's socket; anything else (not a socket, netd gone)
        // is asked again next time
        if rc == -ERR_OPNOTSUPP { osmKnow(i, 1); }
        return 0;
    }
    let shm = mr[1];
    let kick = mr[2];
    let own = mr[3];
    // a dup of a socket already mapped shares its mapping
    var b = 0;
    osmNetLock();
    if kick != 0 { st[0].kick = kick; }
    st[0].kicks[i] = own;
    st[0].fam[i] = 2;
    for j in 0..OSM_FD_MAX {
        if st[0].shm[j] == shm && st[0].base[j] != 0 {
            b = st[0].base[j];
            break;
        }
    }
    osmNetUnlock();
    if b == 0 {
        var [8]int sw = [0; 8];
        sw[0] = shm;
        var [8]int smr = [0; 8];
        let src = osmNetCall(OSM_SLOT_PAGER, OSM_PROC_SHM_MAP, sw, 1, ref smr);
        if src != 0 || smr[1] == 0 { return 0; }
        b = smr[1];
    }
    if osmRd(b) != OSM_SR_MAGIC { return 0; }
    osmNetLock();
    st[0].base[i] = b;
    st[0].shm[i] = shm;
    osmNetUnlock();
    b
}

// osmIsInet: fd is an AF_INET socket
fn osmIsInet(i32 fd) : bool unsafe {
    let i = int(fd);
    if i < 0 || i >= OSM_FD_MAX { return false; }
    osmFresh(i);
    let fam = core.atomicLoad(mem.addr(osmNetSt()[0].fam[i]));
    if fam != 0 { return fam == 2; }
    let _ = osmInetBase(fd);
    core.atomicLoad(mem.addr(osmNetSt()[0].fam[i])) == 2
}

// osmStreamPut: up to n bytes from src into a stream's tx: how many went
// (0: none fit, or it can't take any now)
fn osmStreamPut(i32 fd, int b, *u8 src, int n) : int unsafe {
    let fl = osmRd(b + OSM_C_FLAGS);
    if (fl & (OSM_F_ERR | OSM_F_NOTX)) != 0 || (fl & OSM_F_CONNECTED) == 0 || n <= 0 { return 0; }
    osmLock(b + OSM_C_TXLOCK);
    let r = b + OSM_SR_TX;
    let cap = osmRd(r + 8);
    let tail = osmRd(r + 24);
    var k = cap - (tail - osmRd(r + 16));
    if k > n { k = n; }
    if k > 0 {
        let off = tail % cap;
        let first = k < cap - off ? k : cap - off;
        core.memcpy(core.bitcast<*u8>(r + OSM_RING_HDR + off), src, first);
        if k > first { core.memcpy(core.bitcast<*u8>(r + OSM_RING_HDR), mem.offset(src, first), k - first); }
        osmWr(r + 24, tail + k);
    }
    osmWr(b + OSM_C_TXLOCK, 0);
    if k <= 0 { return 0; }
    osmKick(int(fd), b, OSM_C_KICK);
    k
}

// osmStreamGet: up to n bytes of a stream's rx to dst: how many came
fn osmStreamGet(i32 fd, int b, *u8 dst, int n) : int unsafe {
    if n <= 0 { return 0; }
    osmLock(b + OSM_C_RXLOCK);
    let r = b + OSM_SR_RX;
    let cap = osmRd(r + 8);
    let head = osmRd(r + 16);
    var k = osmRd(r + 24) - head;
    if k > n { k = n; }
    if k > 0 {
        let off = head % cap;
        let first = k < cap - off ? k : cap - off;
        core.memcpy(dst, core.bitcast<*u8>(r + OSM_RING_HDR + off), first);
        if k > first { core.memcpy(mem.offset(dst, first), core.bitcast<*u8>(r + OSM_RING_HDR), k - first); }
        osmWr(r + 16, head + k);
    }
    osmWr(b + OSM_C_RXLOCK, 0);
    if k <= 0 { return 0; }
    osmKick(int(fd), b, OSM_C_ROOM);
    k
}

// osmInetSend: a stream's bytes, as many as fit in tx; when none do, or
// it can't take them (not connected, shut, broken), through init, which
// waits for room or says why
fn osmInetSend(i32 fd, int b, *u8 buf, int n) : int unsafe {
    if n <= 0 { return 0; }
    for i in 0..OSM_SPIN {
        let k = osmStreamPut(fd, b, buf, n);
        if k > 0 { return k; }
        if (osmRd(b + OSM_C_FLAGS) & OSM_F_CONNECTED) == 0 { break; }
        osmYield();
    }
    osmInitSend(fd, buf, n)
}

// osmInetRecv: what rx holds (0 at the end); when it is empty, through
// init, which waits for some or says EAGAIN
fn osmInetRecv(i32 fd, int b, *u8 buf, int n) : int unsafe {
    if n <= 0 { return 0; }
    for i in 0..OSM_SPIN {
        let k = osmStreamGet(fd, b, buf, n);
        if k > 0 { return k; }
        let fl = osmRd(b + OSM_C_FLAGS);
        if (fl & (OSM_F_EOF | OSM_F_ERR)) == OSM_F_EOF { return osmStreamGet(fd, b, buf, n); }
        if (fl & OSM_F_ERR) != 0 { break; }
        osmYield();
    }
    osmInitRecv(fd, buf, n)
}

// osmFramePut: one datagram (n bytes at buf, to be big-endian address be,
// port) into ring r as a frame: whether it fitted
fn osmFramePut(int r, int be, int port, *u8 buf, int n) : bool unsafe {
    if osmRd(r + 32) != 0 { return false; }
    let cap = osmRd(r + 8);
    let len = n + 4;
    let aligned = 8 + ((len + 7) & ~7);
    if aligned > cap { return false; }
    var tail = osmRd(r + 24);
    let used = tail - osmRd(r + 16);
    if cap - used < aligned { return false; }
    let off = tail % cap;
    let rem = cap - off;
    if rem < aligned {
        if cap - used < aligned + rem { return false; }
        let skip = mem.cast<u32>(core.bitcast<*u8>(r + OSM_RING_HDR + off));
        skip[0] = u32.wrap(OSM_RING_SKIP);
        skip[1] = u32(0);
        tail += rem;
        osmWr(r + 24, tail);
    }
    let dst = core.bitcast<*u8>(r + OSM_RING_HDR + tail % cap);
    let hdr = mem.cast<u32>(dst);
    hdr[0] = u32.wrap(len);
    hdr[1] = u32.wrap(port);
    dst[8] = u8.wrap((be >> 24) & 255);
    dst[9] = u8.wrap((be >> 16) & 255);
    dst[10] = u8.wrap((be >> 8) & 255);
    dst[11] = u8.wrap(be & 255);
    if n > 0 { core.memcpy(mem.offset(dst, 12), buf, n); }
    osmWr(r + 24, tail + aligned);
    true
}

// osmFrameGet: the next frame of ring r into buf (cut to n), its sender
// into be and port: the datagram's whole length, -1 when there is none
fn osmFrameGet(int r, *u8 buf, int n, ref int be, ref int port) : int unsafe {
    let cap = osmRd(r + 8);
    var head = osmRd(r + 16);
    let tail = osmRd(r + 24);
    while head < tail {
        let off = head % cap;
        let src = core.bitcast<*u8>(r + OSM_RING_HDR + off);
        let hdr = mem.cast<u32>(src);
        let len = int(hdr[0]);
        if len == OSM_RING_SKIP {
            head += cap - off;
            osmWr(r + 16, head);
            continue;
        }
        port = int(hdr[1]);
        var got = 0;
        if len >= 4 && len <= cap {
            be = (int(src[8]) << 24) | (int(src[9]) << 16) | (int(src[10]) << 8) | int(src[11]);
            got = len - 4;
            let k = got < n ? got : n;
            if k > 0 { core.memcpy(buf, mem.offset(src, 12), k); }
        }
        osmWr(r + 16, head + 8 + ((len + 7) & ~7));
        return got;
    }
    -1
}

// osmPutInet: big-endian address be and port as sockaddr_in into addr,
// when there is room for one
fn osmPutInet(*u8 addr, *u32 len, int be, int port) unsafe {
    if mem.isNull(addr) || mem.isNull(mem.cast<u8>(len)) || int(len[0]) < 16 { return; }
    osmWriteSaIpv4(addr, osmBe(be), port);
    len[0] = u32(16);
}

// osmInetSendTo: one datagram into tx; when tx is full, through init
// (which waits for room, or says EAGAIN) if it fits in one message
fn osmInetSendTo(i32 fd, int b, *u8 buf, int n, int be, int port) : int unsafe {
    if n > OSM_SR_DGRAM_MAX { return int(osmSetErr(ERR_MSGSIZE)); }
    osmLock(b + OSM_C_TXLOCK);
    let ok = osmFramePut(b + OSM_SR_TX, be, port, buf, n);
    osmWr(b + OSM_C_TXLOCK, 0);
    if ok {
        osmKick(int(fd), b, OSM_C_KICK);
        return n;
    }
    if n <= OSM_NET_BYTES_MAX { return osmInitSendToInet(fd, buf, n, be, port); }
    int(osmSetErr(ERR_AGAIN))
}

// osmInetRecvFrom: the next datagram (cut to n) and its sender; when rx
// is empty, through init, which waits for one or says EAGAIN
fn osmInetRecvFrom(i32 fd, int b, *u8 buf, int n, *u8 addr, *u32 alen) : int unsafe {
    let room = n < 0 ? 0 : n;
    var be = 0;
    var port = 0;
    osmLock(b + OSM_C_RXLOCK);
    let got = osmFrameGet(b + OSM_SR_RX, buf, room, ref be, ref port);
    osmWr(b + OSM_C_RXLOCK, 0);
    if got < 0 { return osmInitRecvFromInet(fd, buf, n, addr, alen); }
    osmKick(int(fd), b, OSM_C_ROOM);
    osmPutInet(addr, alen, be, port);
    got < room ? got : room
}

// osmInitSendToInet: a datagram to be:port through init (VFS_SOCKET
// SOCK_SENDTO)
fn osmInitSendToInet(i32 fd, *u8 buf, int n, int be, int port) : int unsafe {
    if n > OSM_NET_BYTES_MAX { return int(osmSetErr(ERR_MSGSIZE)); }
    let words = osmNetPutBytes(buf, n);
    var [8]int w = [0; 8];
    w[0] = OSM_SOCK_SENDTO;
    w[1] = int(fd);
    w[2] = n;
    w[5] = be;
    w[6] = port;
    osmInitRc(osmVfs(OSM_VFS_SOCKET, w, words))
}

// osmInitRecvFromInet: the next datagram and its sender through init
fn osmInitRecvFromInet(i32 fd, *u8 buf, int n, *u8 addr, *u32 alen) : int unsafe {
    var [8]int w = [0; 8];
    w[0] = OSM_SOCK_RECVFROM;
    w[1] = int(fd);
    w[2] = n < OSM_NET_BYTES_MAX ? (n < 0 ? 0 : n) : OSM_NET_BYTES_MAX;
    var [8]int mr = [0; 8];
    let rc = osmNetCall(OSM_SLOT_VFS, OSM_VFS_SOCKET, w, 4, ref mr);
    if rc < 0 { return osmInitRc(rc); }
    if rc > 0 { core.memcpy(buf, core.bitcast<*u8>(osmNetIpcBuf() + OSM_NET_BYTES_AT), rc); }
    osmPutInet(addr, alen, mr[2], mr[3]);
    rc
}

// osmBe: a packed address (osmPackIp) as a big-endian int, and back
fn osmBe(int ip) : int { ((ip & 255) << 24) | (((ip >> 8) & 255) << 16) | (((ip >> 16) & 255) << 8) | ((ip >> 24) & 255) }

// ---------------------------------------------------------------- the calls

fn c_socket(i32 domain, i32 kind, i32 proto) : i32 unsafe {
    let d = int(domain) == 0 ? 2 : int(domain);
    if d != 1 && d != 2 { return osmSetErr(ERR_AFNOSUPPORT); }
    var rc = osmSockOp(OSM_SOCK_OPEN, d, int(kind), 0, 0);
    // netd offers itself to init as it starts: a program started beside it
    // may ask first
    var tries = 0;
    while d == 2 && rc == -ERR_AFNOSUPPORT && tries < 100 && osmNetEp() >= 0 {
        osmSleepMs(20);
        tries += 1;
        rc = osmSockOp(OSM_SOCK_OPEN, d, int(kind), 0, 0);
    }
    if rc >= 0 { osmKnow(rc, d); }
    i32.wrap(osmInitRc(rc))
}

fn c_bind(i32 fd, *u8 addr, u32 len) : i32 unsafe {
    var ip = 0;
    var port = 0;
    if !mem.isNull(addr) && osmReadSaIpv4(addr, ref ip, ref port) {
        return i32.wrap(osmInitRc(osmSockOp(OSM_SOCK_BIND, int(fd), osmBe(ip), port, 0)));
    }
    osmInitNamed(OSM_SOCK_BIND, fd, addr, len)
}

fn c_listen(i32 fd, i32 backlog) : i32 unsafe { i32.wrap(osmInitRc(osmSockOp(OSM_SOCK_LISTEN, int(fd), int(backlog), 0, 0))) }

fn c_accept(i32 fd, *u8 addr, *u32 len) : i32 unsafe {
    if !osmIsInet(fd) {
        let u = osmInitAccept(fd, addr, len);
        if int(u) >= 0 { osmKnow(int(u), 1); }
        return u;
    }
    var [8]int w = [0; 8];
    w[0] = OSM_SOCK_ACCEPT;
    w[1] = int(fd);
    var [8]int mr = [0; 8];
    let rc = osmNetCall(OSM_SLOT_VFS, OSM_VFS_SOCKET, w, 3, ref mr);
    if rc < 0 { return i32.wrap(osmInitRc(rc)); }
    osmKnow(rc, 2);
    osmPutInet(addr, len, mr[2], mr[3]);
    i32.wrap(rc)
}

fn c_connect(i32 fd, *u8 addr, u32 len) : i32 unsafe {
    var ip = 0;
    var port = 0;
    if mem.isNull(addr) || !osmReadSaIpv4(addr, ref ip, ref port) { return osmInitConnect(fd, addr, len); }
    var rc = osmSockOp(OSM_SOCK_CONNECT, int(fd), osmBe(ip), port, 0);
    // init's requests to netd are full for a moment
    var tries = 0;
    while rc == -ERR_AGAIN && tries < 1000 {
        osmYield();
        tries += 1;
        rc = osmSockOp(OSM_SOCK_CONNECT, int(fd), osmBe(ip), port, 0);
    }
    i32.wrap(osmInitRc(rc))
}

// c_close closes a socket, first waking any task waiting on it (and taking
// it out of the poller's set)
fn c_close(i32 fd) : i32 unsafe {
    core.pollClose(int(fd));
    osmForget(int(fd));
    var [8]int w = [0; 8];
    w[0] = int(fd);
    i32.wrap(osmInitRc(osmVfs(OSM_VFS_CLOSE, w, 1)))
}

fn c_setsockopt(i32 fd, i32 level, i32 name, *u8 val, u32 len) : i32 unsafe {
    if int(level) == SOL_SOCKET && !mem.isNull(val) && int(len) >= 4 {
        let _ = osmSockOp(OSM_SOCK_SETOPT, int(fd), SOL_SOCKET, int(name), int(mem.cast<i32>(val)[0]));
    }
    i32(0)
}

fn c_getsockopt(i32 fd, i32 level, i32 name, *u8 val, *u32 len) : i32 unsafe {
    if mem.isNull(val) { return i32(0); }
    // init knows an AF_INET socket's error (netd's), an AF_UNIX one has none
    if int(level) == SOL_SOCKET && (int(name) != SO_ERROR || osmIsInet(fd)) {
        var [8]int w = [0; 8];
        w[0] = OSM_SOCK_GETOPT;
        w[1] = int(fd);
        w[2] = SOL_SOCKET;
        w[3] = int(name);
        var [8]int mr = [0; 8];
        let rc = osmNetCall(OSM_SLOT_VFS, OSM_VFS_SOCKET, w, 4, ref mr);
        if rc < 0 { return i32.wrap(osmInitRc(rc)); }
        mem.cast<i32>(val)[0] = i32.wrap(mr[1]);
        if !mem.isNull(mem.cast<u8>(len)) { len[0] = u32(4); }
        return i32(0);
    }
    if int(level) == SOL_SOCKET && int(name) == SO_ERROR {
        mem.cast<i32>(val)[0] = i32(0);
        if !mem.isNull(mem.cast<u8>(len)) { len[0] = u32(4); }
    }
    i32(0)
}

fn osmParseIpv4(view str s, ref [4]u8 out) : bool {
    let parts = s.split(".");
    if parts.len() != 4 { return false; }
    for i in 0..4 {
        if parts[i].len() == 0 || parts[i].len() > 3 { return false; }
        var v = 0;
        for k in 0..parts[i].len() {
            let b = parts[i].byteAt(k);
            if b < u8(48) || b > u8(57) { return false; }
            v = v * 10 + int(b - u8(48));
        }
        if v > 255 { return false; }
        out[i] = u8.wrap(v);
    }
    true
}

fn osmResolveHost(view str host, ref [4]u8 out) : bool unsafe {
    if host.len() == 0 {
        out = [u8(0), u8(0), u8(0), u8(0)];
        return true;
    }
    if host == "localhost" {
        out = [u8(127), u8(0), u8(0), u8(1)];
        return true;
    }
    if osmParseIpv4(host, ref out) { return true; }
    let ep = osmNetEp();
    if ep < 0 { return false; }
    let len = osmNetPutBytes(host.cstr(), host.len());
    var [8]int w = [0; 8];
    var [8]int mr = [0; 8];
    let rc = osmNetCall(ep, OSM_NET_RESOLVE, w, len, ref mr);
    if rc < 0 { return false; }
    out = [u8.wrap(mr[1]), u8.wrap(mr[2]), u8.wrap(mr[3]), u8.wrap(mr[4])];
    true
}

fn c_getaddrinfo(*u8 host, *u8 port, *u8 hints, *u8 res) : i32 unsafe {
    var hstr = "";
    if !mem.isNull(host) { hstr = core.strFromBytes(host, core.strlen(host)); }
    var pnum = 0;
    if !mem.isNull(port) {
        let ps = core.strFromBytes(port, core.strlen(port));
        for k in 0..ps.len() {
            let b = ps.byteAt(k);
            if b < u8(48) || b > u8(57) { return i32(-8); }
            pnum = pnum * 10 + int(b - u8(48));
        }
    }
    var [4]u8 ip = [u8(0); 4];
    if !osmResolveHost(hstr, ref ip) { return i32(-2); }
    var sockType = 1;
    if !mem.isNull(hints) {
        let st = int(mem.cast<i32>(hints)[2]);
        if st != 0 { sockType = st; }
    }
    // Allocate 64-byte addrinfo + 16-byte sockaddr_in together (80 bytes)
    let blk = mem.alloc<u8>(80);
    core.memset(blk, i32(0), 80);
    let sa = mem.offset(blk, 64);
    osmWriteSaIpv4(sa, osmPackIp(ip[0], ip[1], ip[2], ip[3]), pnum);
    let ai = mem.cast<i32>(blk);
    ai[0] = i32(0);                // ai_flags
    ai[1] = i32(2);                // ai_family = AF_INET
    ai[2] = i32.wrap(sockType);    // ai_socktype
    ai[3] = i32(sockType == 2 ? 17 : 6); // ai_protocol
    ai[4] = i32(16);               // ai_addrlen
    mem.cast<*u8>(mem.offset(blk, AI_ADDR_OFF))[0] = sa;
    mem.cast<*u8>(mem.offset(blk, 40))[0] = mem.null<u8>(); // ai_next
    mem.cast<*u8>(res)[0] = blk;
    i32(0)
}

fn c_freeaddrinfo(*u8 res) unsafe {
    if !mem.isNull(res) { mem.free(res); }
}

fn osmPollInits(*u8 fds, int count, int timeoutNs) : int unsafe {
    let req = mem.cast<i32>(core.calloc(count * 2, 4));
    defer core.free(mem.cast<u8>(req));
    let rev = mem.cast<i32>(core.calloc(count, 4));
    defer core.free(mem.cast<u8>(rev));
    var k = 0;
    for i in 0..count {
        let p = mem.offset(fds, i * POLLFD_SIZE);
        let fd = mem.cast<i32>(p)[0];
        mem.cast<i16>(mem.offset(p, 6))[0] = i16(0);
        if osmIsInit(fd) && k < 472 {
            req[k * 2] = fd;
            req[k * 2 + 1] = i32(mem.cast<i16>(mem.offset(p, 4))[0]);
            k += 1;
        }
    }
    if k == 0 {
        if timeoutNs > 0 { osmSleepMs(timeoutNs / 1000000); }
        return 0;
    }
    let rc = core.osmInitPoll(req, k, timeoutNs, rev);
    var ready = 0;
    var j = 0;
    for i in 0..count {
        let p = mem.offset(fds, i * POLLFD_SIZE);
        let fd = mem.cast<i32>(p)[0];
        if osmIsInit(fd) && j < k {
            let r = rc < 0 ? 32 : int(rev[j]);
            mem.cast<i16>(mem.offset(p, 6))[0] = i16.wrap(r);
            if r != 0 { ready += 1; }
            j += 1;
        }
    }
    ready
}

// c_poll: every socket is init's, so one VFS_POLL waits for them all (a
// negative descriptor is left out, as poll(2) does)
fn c_poll(*u8 fds, u64 n, i32 timeout) : i32 unsafe {
    let limit = int(timeout);
    i32.wrap(osmPollInits(fds, int(n), limit < 0 ? -1 : limit * 1000000))
}

// osmInetName: an AF_INET socket's own address and port, or its peer's
fn osmInetName(i32 fd, bool peer, *u8 addr, *u32 len) : i32 unsafe {
    var [8]int w = [0; 8];
    w[0] = OSM_SOCK_NAME;
    w[1] = int(fd);
    w[2] = peer ? 1 : 0;
    var [8]int mr = [0; 8];
    let rc = osmNetCall(OSM_SLOT_VFS, OSM_VFS_SOCKET, w, 3, ref mr);
    if rc < 0 { return i32.wrap(osmInitRc(rc)); }
    osmPutInet(addr, len, mr[1], mr[2]);
    i32(0)
}

fn c_getsockname(i32 fd, *u8 addr, *u32 len) : i32 unsafe {
    if osmIsInet(fd) { return osmInetName(fd, false, addr, len); }
    osmInitName(fd, false, addr, len)
}

fn c_getpeername(i32 fd, *u8 addr, *u32 len) : i32 unsafe {
    if osmIsInet(fd) { return osmInetName(fd, true, addr, len); }
    osmInitName(fd, true, addr, len)
}

fn c_shutdown(i32 fd, i32 how) : i32 unsafe { i32.wrap(osmInitRc(osmSockOp(OSM_SOCK_SHUTDOWN, int(fd), int(how), 0, 0))) }

fn c_sendto(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, u32 len) : int unsafe {
    var ip = 0;
    var port = 0;
    let b = osmInetBase(fd);
    if b == 0 {
        if mem.isNull(addr) { return osmInitSend(fd, buf, n); }
        if osmReadSaIpv4(addr, ref ip, ref port) { return osmInitSendToInet(fd, buf, n, osmBe(ip), port); }
        return osmInitSendTo(fd, buf, n, addr, len);
    }
    if osmRd(b + OSM_C_TYPE) != OSM_SOCK_DGRAM { return osmInetSend(fd, b, buf, n); }
    var be = 0;
    if mem.isNull(addr) {
        be = osmRd(b + OSM_C_PADDR);
        port = osmRd(b + OSM_C_PPORT);
        if port == 0 { return int(osmSetErr(ERR_DESTADDRREQ)); }
    } else {
        if !osmReadSaIpv4(addr, ref ip, ref port) { return int(osmSetErr(ERR_AFNOSUPPORT)); }
        be = osmBe(ip);
    }
    osmInetSendTo(fd, b, buf, n, be, port)
}

fn c_recvfrom(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, *u32 len) : int unsafe {
    let b = osmInetBase(fd);
    if b == 0 {
        if mem.isNull(addr) { return osmInitRecv(fd, buf, n); }
        if osmIsInet(fd) { return osmInitRecvFromInet(fd, buf, n, addr, len); }
        return osmInitRecvFrom(fd, buf, n, addr, len);
    }
    if osmRd(b + OSM_C_TYPE) == OSM_SOCK_DGRAM { return osmInetRecvFrom(fd, b, buf, n, addr, len); }
    osmInetRecv(fd, b, buf, n)
}

fn c_send(i32 fd, *u8 buf, int n, i32 flags) : int unsafe { c_sendto(fd, buf, n, flags, mem.null<u8>(), u32(0)) }

fn c_recv(i32 fd, *u8 buf, int n, i32 flags) : int unsafe { c_recvfrom(fd, buf, n, flags, mem.null<u8>(), mem.null<u32>()) }

fn refuseFast(i32 fd) {}
fn sockInit(i32 fd) {}

fn setNonBlocking(i32 fd) unsafe { osmInitNonBlock(fd, true); }

fn sockErr() : int unsafe { int(core.errnoPtr()[0]) }
fn errWouldBlock(int e) : bool { e == EAGAIN || e == EINTR }
fn errInProgress(int e) : bool { e == EINPROGRESS || e == EAGAIN || e == EINTR }

fn pollSet(*u8 fds, int i, i32 fd) unsafe {
    let p = mem.offset(fds, i * POLLFD_SIZE);
    mem.cast<i32>(p)[0] = fd;
    mem.cast<i16>(mem.offset(p, 4))[0] = i16(POLLIN);
    mem.cast<i16>(mem.offset(p, 6))[0] = i16(0);
}

fn pollReady(*u8 fds, int i) : bool unsafe { mem.cast<i16>(mem.offset(fds, i * POLLFD_SIZE + 6))[0] != i16(0) }

fn pollSetEv(*u8 fds, int i, i32 fd, bool write) unsafe {
    let p = mem.offset(fds, i * POLLFD_SIZE);
    mem.cast<i32>(p)[0] = fd;
    mem.cast<i16>(mem.offset(p, 4))[0] = i16(write ? POLLOUT : POLLIN);
    mem.cast<i16>(mem.offset(p, 6))[0] = i16(0);
}

fn saFamily(*u8 sa) : i32 unsafe { i32(mem.cast<u16>(sa)[0]) }

fn saSetFamily(*u8 sa, i32 family, int len) unsafe {
    mem.cast<u16>(sa)[0] = u16.wrap(int(family));
}

fn lingerFill(*u8 p, bool on, int secs) : u32 unsafe {
    mem.cast<i32>(p)[0] = on ? i32(1) : i32(0);
    mem.cast<i32>(mem.offset(p, 4))[0] = i32.wrap(secs);
    u32(8)
}

fn lingerRead(*u8 p) : int unsafe {
    if mem.cast<i32>(p)[0] == i32(0) { return -1; }
    int(mem.cast<i32>(mem.offset(p, 4))[0])
}

fn bindDevice(i32 fd, i32 family, str name) : void ! NetError {
    NetError.Io("bindDevice not supported on OSMX")
}

// Datagram batches go through the socket's rings in one go (ryan/osmx#310):
// a batch takes the ring's lock once, moves every datagram that fits, and
// wakes netd once (when it waits) for the lot, where a datagram a call
// could wake it for each. A socket without a segment does a datagram a
// call, through init.

// dgRecv takes every datagram rx holds, up to b's capacity. An empty rx
// says EAGAIN here (recvBatch then waits on the poller) without asking init:
// only a broken socket asks init, for its error.
fn dgRecv(i32 fd, ref Datagrams b, *SockBox sb) : int unsafe {
    let at = osmInetBase(fd);
    if at == 0 || osmRd(at + OSM_C_TYPE) != OSM_SOCK_DGRAM { return dgRecvLoop(fd, ref b); }
    let r = at + OSM_SR_RX;
    var k = 0;
    osmLock(at + OSM_C_RXLOCK);
    while k < b.cap {
        var be = 0;
        var port = 0;
        let got = osmFrameGet(r, dgData(b, k), b.slotSize, ref be, ref port);
        if got < 0 { break; }
        dgLens(b)[k] = got > b.slotSize ? b.slotSize : got;
        osmWriteSaIpv4(dgName(b, k), osmBe(be), port);
        dgNameLens(b)[k] = 16;
        k += 1;
    }
    osmWr(at + OSM_C_RXLOCK, 0);
    if k > 0 {
        osmKick(int(fd), at, OSM_C_ROOM);
        return k;
    }
    if (osmRd(at + OSM_C_FLAGS) & OSM_F_ERR) != 0 { return dgRecvLoop(fd, ref b); }
    let _ = osmSetErr(EAGAIN);
    -1
}

// dgSend puts datagrams from..b.len of b into tx as far as they fit. When
// not even the first does (tx full, or one tx doesn't take: too big, not
// AF_INET), that one goes alone, as sendTo sends it, for its answer.
fn dgSend(i32 fd, view Datagrams b, int from, *SockBox sb) : int unsafe {
    let fam = sb[0].family;
    let at = osmInetBase(fd);
    if at == 0 || osmRd(at + OSM_C_TYPE) != OSM_SOCK_DGRAM { return dgSendLoop(fd, b, from, fam); }
    let t = at + OSM_SR_TX;
    var k = from;
    osmLock(at + OSM_C_TXLOCK);
    while k < b.n {
        let n = dgLens(b)[k];
        if n > OSM_SR_DGRAM_MAX { break; }
        let to = forFamily(addrFromRaw(dgName(b, k), dgNameLens(b)[k], true, false), fam);
        var ip = 0;
        var port = 0;
        if !osmReadSaIpv4(mem.cast<u8>(mem.addr(to.bytes)), ref ip, ref port) || port == 0 { break; }
        if !osmFramePut(t, osmBe(ip), port, dgData(b, k), n) { break; }
        k += 1;
    }
    osmWr(at + OSM_C_TXLOCK, 0);
    if k > from {
        osmKick(int(fd), at, OSM_C_KICK);
        return k - from;
    }
    if from >= b.n { return 0; }
    let to = forFamily(addrFromRaw(dgName(b, from), dgNameLens(b)[from], true, false), fam);
    let w = c_sendto(fd, dgData(b, from), dgLens(b)[from], MSG_NOSIGNAL, mem.cast<u8>(mem.addr(to.bytes)), to.len);
    w < 0 ? -1 : 1
}

// no UDP GRO here
fn udpSetGro(i32 fd, bool on) : bool { false }
