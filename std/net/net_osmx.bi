// Socket layer on OSMX. AF_INET speaks directly to OSMX's "net" service
// (netd) over microkernel IPC (NIC/WireGuard TCP and 127.0.0.1 loopback,
// UDP), with sockets numbered from OSM_SOCK_BASE in a table of this
// process's own. AF_UNIX sockets are init's descriptors (VFS_SOCKET): small
// numbers, read and written like a pipe, inherited, dup'd and waited on
// (VFS_POLL) as any of init's descriptors are.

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
const OSM_NET_SYS_TLS = 13;
const OSM_NET_SLOT_PROC = 2;
const OSM_NET_PROC_LOOKUP = 14;
const OSM_NET_PROC_SLEEP = 16;
const OSM_NET_IPCBUF_FALLBACK = 549756862464;
const OSM_NET_BYTES_AT = 64;
const OSM_NET_BYTES_MAX = 3776;
const OSM_NET_RECV_SLOT_OFF = 3992;
const OSM_NET_USER_SLOT_EP = 14400; // dedicated slot for "net" service cap

const OSM_NET_RESOLVE = 4;
const OSM_NET_SOCK_CONNECT = 15;
const OSM_NET_SOCK_SEND = 16;
const OSM_NET_SOCK_RECV = 17;
const OSM_NET_SOCK_CLOSE = 18;
const OSM_NET_SOCK_LISTEN = 19;
const OSM_NET_SOCK_ACCEPT = 20;
const OSM_NET_SOCK_UNLISTEN = 21;
const OSM_NET_SOCK_POLL = 23;
// UDP (netd's NET_UDP_*): bind -> socket id, port; send: socket, address
// (big-endian), port, length, the bytes -> sent or -errno; recv: socket,
// maxLen, timeout ms -> length, address, port, whole length, the bytes
const OSM_NET_UDP_BIND = 27;
const OSM_NET_UDP_SEND = 28;
const OSM_NET_UDP_RECV = 29;
const OSM_NET_SOCK_NOTIFY = 30;
const OSM_PROC_SHM_CREATE = 19;
const OSM_PROC_SHM_GRANT = 44;
const ERR_MSGSIZE = 90;
const ERR_NOSYS = 38;

const OSM_SOCK_BASE = 10000;
const OSM_SOCK_MAX = 512;

struct OsmSock {
    int inUse;       // 0 free, 1 open
    int kind;        // 0 unbound, 1 listener, 2 connected stream
    int netId;       // netd listener id or TCB conn id
    int nonBlock;    // 1 non-blocking
    int localIp;     // packed 4 bytes (b0 | b1<<8 | b2<<16 | b3<<24)
    int localPort;   // host byte order
    int peerIp;
    int peerPort;
    int dgram;       // 1: a UDP socket (netId its netd socket, once bound)
}

struct OsmNetState {
    int lock;
    int ep;
    [512]OsmSock socks;
}

fn osmNetSt() : *OsmNetState unsafe { core.static<OsmNetState>("net.osmx.state") }

// The word the runtime's poller waits on, in a page this process shares
// with netd: netd bumps it when a socket told of it (osmNotify) becomes
// ready. state 0: not made yet, 1: made, -1: none (an older netd, or no
// shared memory): the poller then looks on its own as before. active: the
// poller waits on it (from netd's first yes)
struct OsmNotifyState {
    int state;
    int active;
    int shm;
    int va;
}

fn osmNotifySt() : *OsmNotifyState unsafe { core.static<OsmNotifyState>("net.osmx.notify") }

// osmNotifyGrant lets the netd running now map the page (a grant names the
// pid that had the name when it was made)
fn osmNotifyGrant(int id) : int unsafe {
    let nm = "net";
    let len = osmNetPutBytes(nm.cstr(), nm.len());
    var [8]int gw = [0; 8];
    gw[0] = id;
    var [8]int gmr = [0; 8];
    osmNetCall(OSM_NET_SLOT_PROC, OSM_PROC_SHM_GRANT, gw, len, ref gmr)
}

fn osmNotifyCall(int ep, int nid, int shm) : int unsafe {
    var [8]int w = [0; 8];
    w[0] = nid;
    w[1] = shm;
    w[2] = 0;
    var [8]int mr = [0; 8];
    osmNetCall(ep, OSM_NET_SOCK_NOTIFY, w, 3, ref mr)
}

// osmNotify: netd tells the poller when socket nid becomes ready
fn osmNotify(int nid) unsafe {
    let ns = osmNotifySt();
    if core.atomicLoad(mem.addr(ns[0].state)) < 0 || nid <= 0 { return; }
    let ep = osmNetEp();
    if ep < 0 { return; }
    osmNetLock();
    if ns[0].state == 0 {
        var [8]int w = [0; 8];
        var [8]int mr = [0; 8];
        w[0] = 4096;
        let rc = osmNetCall(OSM_NET_SLOT_PROC, OSM_PROC_SHM_CREATE, w, 1, ref mr);
        if rc != 0 || osmNotifyGrant(mr[1]) != 0 {
            ns[0].state = -1;
        } else {
            ns[0].shm = mr[1];
            ns[0].va = mr[2];
            ns[0].state = 1;
        }
    }
    let state = ns[0].state;
    let shm = ns[0].shm;
    osmNetUnlock();
    if state != 1 { return; }
    var rc = osmNotifyCall(ep, nid, shm);
    if rc == -22 {
        // netd restarted since the grant, or the socket is gone already
        let _ = osmNotifyGrant(shm);
        rc = osmNotifyCall(ep, nid, shm);
    }
    osmNetLock();
    if rc == 0 && ns[0].active == 0 && ns[0].state == 1 {
        ns[0].active = 1;
        core.osmPollUseWord(ns[0].va);
    } else if rc == -ERR_NOSYS {
        // a netd that doesn't tell: regular looks, as before
        ns[0].state = -1;
        if ns[0].active != 0 {
            ns[0].active = 0;
            core.osmPollUseWord(0);
        }
    }
    osmNetUnlock();
}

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

fn osmNetIpcBuf() : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(OSM_NET_SYS_TLS);
    r[1] = u64(2);
    osmNetSyscall(mem.addr(r[0]));
    let va = core.bitcast<int>(r[0]);
    va != 0 ? va : OSM_NET_IPCBUF_FALLBACK
}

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

// osmIsInit: fd is one of init's descriptors (an AF_UNIX socket here),
// not one of netd's sockets in this process's table
fn osmIsInit(i32 fd) : bool { int(fd) >= 0 && int(fd) < OSM_SOCK_BASE }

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

fn osmSockIdx(i32 fd) : int {
    let i = int(fd) - OSM_SOCK_BASE;
    if i < 0 || i >= OSM_SOCK_MAX { return -1; }
    i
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

fn c_socket(i32 domain, i32 kind, i32 proto) : i32 unsafe {
    if int(domain) == 1 { return i32.wrap(osmInitRc(osmSockOp(OSM_SOCK_OPEN, 1, int(kind), 0, 0))); }
    if int(domain) != 2 && int(domain) != 0 { return osmSetErr(ERR_AFNOSUPPORT); }
    let st = osmNetSt();
    osmNetLock();
    for i in 0..OSM_SOCK_MAX {
        if st[0].socks[i].inUse == 0 {
            st[0].socks[i] = OsmSock { inUse: 1, kind: 0, netId: 0, nonBlock: 0, localIp: 0, localPort: 0, peerIp: 0, peerPort: 0, dgram: (int(kind) & 15) == 2 ? 1 : 0 };
            osmNetUnlock();
            return i32.wrap(OSM_SOCK_BASE + i);
        }
    }
    osmNetUnlock();
    osmSetErr(24) // EMFILE
}

fn c_bind(i32 fd, *u8 addr, u32 len) : i32 unsafe {
    if osmIsInit(fd) { return osmInitNamed(OSM_SOCK_BIND, fd, addr, len); }
    let idx = osmSockIdx(fd);
    if idx < 0 { return osmSetErr(9); }
    var ip = 0;
    var port = 0;
    if !osmReadSaIpv4(addr, ref ip, ref port) { return osmSetErr(ERR_AFNOSUPPORT); }
    let st = osmNetSt();
    osmNetLock();
    if st[0].socks[idx].inUse == 0 { osmNetUnlock(); return osmSetErr(9); }
    st[0].socks[idx].localIp = ip;
    st[0].socks[idx].localPort = port;
    let dgram = st[0].socks[idx].dgram;
    osmNetUnlock();
    if dgram != 0 {
        let e = osmUdpBound(idx);
        if e != 0 { return osmSetErr(e); }
    }
    i32(0)
}

// osmBe: a packed address (osmPackIp) as netd's big-endian int
fn osmBe(int ip) : int { ((ip & 255) << 24) | (((ip >> 8) & 255) << 16) | (((ip >> 16) & 255) << 8) | ((ip >> 24) & 255) }

// osmUdpBound: UDP socket idx has its netd socket (bound to its local
// address and port, 0 for any); 0, or the errno
fn osmUdpBound(int idx) : int unsafe {
    let st = osmNetSt();
    osmNetLock();
    let nid = st[0].socks[idx].netId;
    let ip = st[0].socks[idx].localIp;
    let port = st[0].socks[idx].localPort;
    osmNetUnlock();
    if nid > 0 { return 0; }
    let ep = osmNetEp();
    if ep < 0 { return ERR_NETDOWN; }
    var [8]int w = [0; 8];
    w[0] = port;
    w[1] = osmBe(ip);
    var [8]int mr = [0; 8];
    let id = osmNetCall(ep, OSM_NET_UDP_BIND, w, 2, ref mr);
    if id <= 0 {
        if id == -ERR_NOSYS { return ERR_AFNOSUPPORT; }
        return id == -ERR_ADDRINUSE ? ERR_ADDRINUSE : ERR_NETDOWN;
    }
    osmNetLock();
    st[0].socks[idx].netId = id;
    st[0].socks[idx].localPort = mr[1];
    osmNetUnlock();
    osmNotify(id);
    0
}

fn osmUdpSend(int idx, *u8 buf, int n, int ip, int port) : int unsafe {
    let e = osmUdpBound(idx);
    if e != 0 { return int(osmSetErr(e)); }
    if n > OSM_NET_BYTES_MAX { return int(osmSetErr(ERR_MSGSIZE)); }
    let ep = osmNetEp();
    if ep < 0 { return int(osmSetErr(ERR_NETDOWN)); }
    let st = osmNetSt();
    osmNetLock();
    let nid = st[0].socks[idx].netId;
    osmNetUnlock();
    let len = osmNetPutBytes(buf, n);
    var [8]int w = [0; 8];
    w[0] = nid;
    w[1] = osmBe(ip);
    w[2] = port;
    w[3] = n;
    var [8]int mr = [0; 8];
    let rc = osmNetCall(ep, OSM_NET_UDP_SEND, w, len, ref mr);
    if rc < 0 { return int(osmSetErr(-rc)); }
    rc
}

// osmUdpRecv: the next datagram into buf (cut to n), its sender into addr
// when there is one; a blocking socket waits for it
fn osmUdpRecv(int idx, *u8 buf, int n, *u8 addr, *u32 alen) : int unsafe {
    let e = osmUdpBound(idx);
    if e != 0 { return int(osmSetErr(e)); }
    let ep = osmNetEp();
    if ep < 0 { return int(osmSetErr(ERR_NETDOWN)); }
    let st = osmNetSt();
    osmNetLock();
    let nid = st[0].socks[idx].netId;
    let nb = st[0].socks[idx].nonBlock;
    osmNetUnlock();
    loop {
        var [8]int w = [0; 8];
        w[0] = nid;
        w[1] = n < OSM_NET_BYTES_MAX ? (n < 1 ? 1 : n) : OSM_NET_BYTES_MAX;
        w[2] = nb != 0 ? 0 : 1000;
        var [8]int mr = [0; 8];
        let rc = osmNetCall(ep, OSM_NET_UDP_RECV, w, 3, ref mr);
        if rc == -11 && nb == 0 { continue; }
        if rc < 0 { return int(osmSetErr(-rc)); }
        if rc > 0 && n > 0 {
            let src = core.bitcast<*u8>(osmNetIpcBuf() + OSM_NET_BYTES_AT);
            core.memcpy(buf, src, rc < n ? rc : n);
        }
        if !mem.isNull(addr) && !mem.isNull(mem.cast<u8>(alen)) && int(alen[0]) >= 16 {
            let a = mr[1];
            osmWriteSaIpv4(addr, osmPackIp(u8.wrap(a >> 24), u8.wrap(a >> 16), u8.wrap(a >> 8), u8.wrap(a)), mr[2]);
            alen[0] = u32(16);
        }
        return rc;
    }
    0
}

fn c_listen(i32 fd, i32 backlog) : i32 unsafe {
    if osmIsInit(fd) { return i32.wrap(osmInitRc(osmSockOp(OSM_SOCK_LISTEN, int(fd), int(backlog), 0, 0))); }
    let idx = osmSockIdx(fd);
    if idx < 0 { return osmSetErr(9); }
    let ep = osmNetEp();
    if ep < 0 { return osmSetErr(ERR_NETDOWN); }
    let st = osmNetSt();
    osmNetLock();
    let port = st[0].socks[idx].localPort;
    osmNetUnlock();
    var [8]int w = [0; 8];
    w[0] = port;
    var [8]int mr = [0; 8];
    let lid = osmNetCall(ep, OSM_NET_SOCK_LISTEN, w, 1, ref mr);
    if lid <= 0 {
        if lid == -38 { osmNetForget(ep); }
        return osmSetErr(lid == -16 ? ERR_ADDRINUSE : ERR_ACCES);
    }
    let actualPort = mr[1] > 0 ? mr[1] : port;
    osmNetLock();
    st[0].socks[idx].kind = 1;
    st[0].socks[idx].netId = lid;
    st[0].socks[idx].localPort = actualPort;
    osmNetUnlock();
    osmNotify(lid);
    i32(0)
}

fn c_accept(i32 fd, *u8 addr, *u32 len) : i32 unsafe {
    if osmIsInit(fd) { return osmInitAccept(fd, addr, len); }
    let idx = osmSockIdx(fd);
    if idx < 0 { return osmSetErr(9); }
    let ep = osmNetEp();
    if ep < 0 { return osmSetErr(ERR_NETDOWN); }
    let st = osmNetSt();
    osmNetLock();
    let kind = st[0].socks[idx].kind;
    let lid = st[0].socks[idx].netId;
    let nb = st[0].socks[idx].nonBlock;
    let lIp = st[0].socks[idx].localIp;
    let lPort = st[0].socks[idx].localPort;
    osmNetUnlock();
    if kind != 1 || lid <= 0 { return osmSetErr(22); }
    var [8]int w = [0; 8];
    w[0] = lid;
    w[1] = nb != 0 ? 0 : 200;
    var [8]int mr = [0; 8];
    let cid = osmNetCall(ep, OSM_NET_SOCK_ACCEPT, w, 2, ref mr);
    if cid <= 0 {
        if cid == -11 { return osmSetErr(EAGAIN); }
        if cid == -38 { osmNetForget(ep); }
        return osmSetErr(5);
    }
    let pIp = osmPackIp(u8.wrap(mr[1]), u8.wrap(mr[2]), u8.wrap(mr[3]), u8.wrap(mr[4]));
    let pPort = mr[5];
    osmNetLock();
    var newIdx = -1;
    for i in 0..OSM_SOCK_MAX {
        if st[0].socks[i].inUse == 0 {
            st[0].socks[i] = OsmSock {
                inUse: 1,
                kind: 2,
                netId: cid,
                nonBlock: 0,
                localIp: lIp,
                localPort: lPort,
                peerIp: pIp,
                peerPort: pPort,
                dgram: 0,
            };
            newIdx = i;
            break;
        }
    }
    osmNetUnlock();
    if newIdx < 0 {
        var [8]int cw = [0; 8];
        cw[0] = cid;
        var [8]int cmr = [0; 8];
        let _ = osmNetCall(ep, OSM_NET_SOCK_CLOSE, cw, 1, ref cmr);
        return osmSetErr(24);
    }
    osmNotify(cid);
    if !mem.isNull(addr) && !mem.isNull(mem.cast<u8>(len)) && int(len[0]) >= 16 {
        osmWriteSaIpv4(addr, pIp, pPort);
        len[0] = u32(16);
    }
    i32.wrap(OSM_SOCK_BASE + newIdx)
}

fn c_connect(i32 fd, *u8 addr, u32 len) : i32 unsafe {
    if osmIsInit(fd) { return osmInitConnect(fd, addr, len); }
    let idx = osmSockIdx(fd);
    if idx < 0 { return osmSetErr(9); }
    var ip = 0;
    var port = 0;
    if !osmReadSaIpv4(addr, ref ip, ref port) { return osmSetErr(ERR_AFNOSUPPORT); }
    if osmIsDgram(idx) {
        let e = osmUdpBound(idx);
        if e != 0 { return osmSetErr(e); }
        let st = osmNetSt();
        osmNetLock();
        st[0].socks[idx].kind = 2;
        st[0].socks[idx].peerIp = ip;
        st[0].socks[idx].peerPort = port;
        osmNetUnlock();
        return i32(0);
    }
    let ep = osmNetEp();
    if ep < 0 { return osmSetErr(ERR_NETDOWN); }
    var [8]int w = [0; 8];
    w[0] = ip & 255;
    w[1] = (ip >> 8) & 255;
    w[2] = (ip >> 16) & 255;
    w[3] = (ip >> 24) & 255;
    w[4] = port;
    var [8]int mr = [0; 8];
    let cid = osmNetCall(ep, OSM_NET_SOCK_CONNECT, w, 5, ref mr);
    if cid <= 0 {
        if cid == -38 { osmNetForget(ep); }
        return osmSetErr(ERR_CONNREFUSED);
    }
    let st = osmNetSt();
    osmNetLock();
    st[0].socks[idx].kind = 2;
    st[0].socks[idx].netId = cid;
    st[0].socks[idx].peerIp = ip;
    st[0].socks[idx].peerPort = port;
    if st[0].socks[idx].localIp == 0 {
        st[0].socks[idx].localIp = (ip & 255) == 127 ? osmPackIp(u8(127), u8(0), u8(0), u8(1)) : 0;
    }
    osmNetUnlock();
    osmNotify(cid);
    i32(0)
}

fn c_close(i32 fd) : i32 unsafe {
    if osmIsInit(fd) {
        var [8]int w = [0; 8];
        w[0] = int(fd);
        return i32.wrap(osmInitRc(osmVfs(OSM_VFS_CLOSE, w, 1)));
    }
    let idx = osmSockIdx(fd);
    if idx < 0 { return i32(0); }
    let st = osmNetSt();
    osmNetLock();
    let used = st[0].socks[idx].inUse;
    let kind = st[0].socks[idx].kind;
    let nid = st[0].socks[idx].netId;
    st[0].socks[idx].inUse = 0;
    st[0].socks[idx].kind = 0;
    st[0].socks[idx].netId = 0;
    osmNetUnlock();
    if used != 0 && nid > 0 {
        let ep = osmNetEp();
        if ep >= 0 {
            var [8]int w = [0; 8];
            w[0] = nid;
            var [8]int mr = [0; 8];
            let lbl = kind == 1 ? OSM_NET_SOCK_UNLISTEN : OSM_NET_SOCK_CLOSE;
            let _ = osmNetCall(ep, lbl, w, 1, ref mr);
        }
    }
    i32(0)
}

// options init doesn't keep (TCP's, on a Unix socket) are taken and ignored
fn c_setsockopt(i32 fd, i32 level, i32 name, *u8 val, u32 len) : i32 unsafe {
    if osmIsInit(fd) && int(level) == SOL_SOCKET && !mem.isNull(val) && int(len) >= 4 {
        let _ = osmSockOp(OSM_SOCK_SETOPT, int(fd), SOL_SOCKET, int(name), int(mem.cast<i32>(val)[0]));
    }
    i32(0)
}

fn c_getsockopt(i32 fd, i32 level, i32 name, *u8 val, *u32 len) : i32 unsafe {
    if osmIsInit(fd) && int(level) == SOL_SOCKET && int(name) != SO_ERROR && !mem.isNull(val) {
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
    if int(level) == SOL_SOCKET && int(name) == SO_ERROR && !mem.isNull(val) {
        mem.cast<i32>(val)[0] = i32(0);
        if !mem.isNull(mem.cast<u8>(len)) { len[0] = u32(4); }
        return i32(0);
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

fn osmPollOne(i32 fd, bool wantWrite) : int unsafe {
    if osmIsInit(fd) { return osmInitReadyMask(fd, wantWrite); }
    let idx = osmSockIdx(fd);
    if idx < 0 { return POLLIN; }
    let st = osmNetSt();
    osmNetLock();
    let used = st[0].socks[idx].inUse;
    let nid = st[0].socks[idx].netId;
    let dgram = st[0].socks[idx].dgram;
    osmNetUnlock();
    if used != 0 && dgram != 0 && nid <= 0 { return POLLOUT; }
    if used == 0 || nid <= 0 { return 0; }
    let ep = osmNetEp();
    if ep < 0 { return 0; }
    var [8]int w = [0; 8];
    w[0] = nid;
    w[1] = wantWrite ? 1 : 0;
    var [8]int mr = [0; 8];
    let mask = osmNetCall(ep, OSM_NET_SOCK_POLL, w, 2, ref mr);
    mask < 0 ? 16 : mask
}

// osmPollInits: one VFS_POLL for the entries of fds (count pollfds) that
// are init's descriptors, waiting up to timeoutNs (-1: no limit); their
// revents filled in -> how many are ready
fn osmPollInits(*u8 fds, int count, int timeoutNs) : int unsafe {
    let req = mem.cast<i32>(core.calloc(count * 2, 4));
    defer core.free(mem.cast<u8>(req));
    let rev = mem.cast<i32>(core.calloc(count, 4));
    defer core.free(mem.cast<u8>(rev));
    var k = 0;
    for i in 0..count {
        let p = mem.offset(fds, i * POLLFD_SIZE);
        let fd = mem.cast<i32>(p)[0];
        if osmIsInit(fd) && k < 472 {
            req[k * 2] = fd;
            req[k * 2 + 1] = i32(mem.cast<i16>(mem.offset(p, 4))[0]);
            k += 1;
        }
    }
    if k == 0 { return 0; }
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

fn c_poll(*u8 fds, u64 n, i32 timeout) : i32 unsafe {
    let count = int(n);
    var waited = 0;
    let limit = int(timeout);
    var nInit = 0;
    var nNet = 0;
    for i in 0..count {
        let fd = mem.cast<i32>(mem.offset(fds, i * POLLFD_SIZE))[0];
        if osmIsInit(fd) { nInit += 1; } else if int(fd) >= OSM_SOCK_BASE { nNet += 1; }
    }
    loop {
        // netd's word for this process, read before the look: a socket
        // that becomes ready after it changes the word, so the wait below
        // ends at once rather than at its next look
        let word = core.osmPollNotified() ? core.osmPollWord() : mem.null<int>();
        let seen = mem.isNull(word) ? 0 : core.atomicLoad(word);
        var ready = 0;
        if nInit > 0 {
            // only init's descriptors: init waits for them, the whole time
            let ns = nNet == 0 && limit != 0 ? (limit < 0 ? -1 : (limit - waited) * 1000000) : 0;
            ready += osmPollInits(fds, count, ns);
        }
        for i in 0..count {
            let p = mem.offset(fds, i * POLLFD_SIZE);
            let fd = mem.cast<i32>(p)[0];
            if osmIsInit(fd) { continue; }
            let ev = int(mem.cast<i16>(mem.offset(p, 4))[0]);
            let wantW = (ev & POLLOUT) != 0;
            let mask = int(fd) < 0 ? 0 : osmPollOne(fd, wantW);
            let rev = (mask & ev) | (mask & 16);
            mem.cast<i16>(mem.offset(p, 6))[0] = i16.wrap(rev);
            if rev != 0 { ready += 1; }
        }
        if ready > 0 || limit == 0 { return i32.wrap(ready); }
        if nNet == 0 {
            if nInit > 0 && limit > 0 { return i32(0); }
            if nInit > 0 { continue; }
        }
        if limit > 0 && waited >= limit { return i32(0); }
        if !mem.isNull(word) {
            // woken by netd (or the runtime's own poller wake): look again;
            // a look now and then in case, as the poller does
            let step = (limit > 0 && limit - waited < 250) ? (limit - waited) : 250;
            let t0 = core.nowNanos();
            let _ = core.osmFutexWait(word, seen, step * 1000000);
            waited += (core.nowNanos() - t0) / 1000000;
            continue;
        }
        let step = (limit > 0 && limit - waited < 5) ? (limit - waited) : 5;
        var [8]int sw = [0; 8];
        sw[0] = step * 1000000;
        var [8]int smr = [0; 8];
        let _ = osmNetCall(OSM_NET_SLOT_PROC, OSM_NET_PROC_SLEEP, sw, 1, ref smr);
        waited += step;
    }
}

fn c_getsockname(i32 fd, *u8 addr, *u32 len) : i32 unsafe {
    if osmIsInit(fd) { return osmInitName(fd, false, addr, len); }
    let idx = osmSockIdx(fd);
    if idx < 0 { return osmSetErr(9); }
    let st = osmNetSt();
    osmNetLock();
    let ip = st[0].socks[idx].localIp;
    let port = st[0].socks[idx].localPort;
    osmNetUnlock();
    if !mem.isNull(addr) && !mem.isNull(mem.cast<u8>(len)) && int(len[0]) >= 16 {
        osmWriteSaIpv4(addr, ip, port);
        len[0] = u32(16);
    }
    i32(0)
}

fn c_getpeername(i32 fd, *u8 addr, *u32 len) : i32 unsafe {
    if osmIsInit(fd) { return osmInitName(fd, true, addr, len); }
    let idx = osmSockIdx(fd);
    if idx < 0 { return osmSetErr(9); }
    let st = osmNetSt();
    osmNetLock();
    let ip = st[0].socks[idx].peerIp;
    let port = st[0].socks[idx].peerPort;
    osmNetUnlock();
    if !mem.isNull(addr) && !mem.isNull(mem.cast<u8>(len)) && int(len[0]) >= 16 {
        osmWriteSaIpv4(addr, ip, port);
        len[0] = u32(16);
    }
    i32(0)
}

fn c_shutdown(i32 fd, i32 how) : i32 unsafe {
    if osmIsInit(fd) { return i32.wrap(osmInitRc(osmSockOp(OSM_SOCK_SHUTDOWN, int(fd), int(how), 0, 0))); }
    i32(0)
}

fn osmIsDgram(int idx) : bool unsafe {
    let st = osmNetSt();
    osmNetLock();
    let d = st[0].socks[idx].inUse != 0 && st[0].socks[idx].dgram != 0;
    osmNetUnlock();
    d
}

fn c_sendto(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, u32 len) : int unsafe {
    if osmIsInit(fd) { return mem.isNull(addr) ? osmInitSend(fd, buf, n) : osmInitSendTo(fd, buf, n, addr, len); }
    let idx = osmSockIdx(fd);
    if idx < 0 || !osmIsDgram(idx) { return c_send(fd, buf, n, flags); }
    var ip = 0;
    var port = 0;
    if mem.isNull(addr) {
        let st = osmNetSt();
        osmNetLock();
        ip = st[0].socks[idx].peerIp;
        port = st[0].socks[idx].peerPort;
        osmNetUnlock();
        if port == 0 { return int(osmSetErr(89)); } // EDESTADDRREQ
    } else if !osmReadSaIpv4(addr, ref ip, ref port) {
        return int(osmSetErr(ERR_AFNOSUPPORT));
    }
    osmUdpSend(idx, buf, n, ip, port)
}

fn c_recvfrom(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, *u32 len) : int unsafe {
    if osmIsInit(fd) { return mem.isNull(addr) ? osmInitRecv(fd, buf, n) : osmInitRecvFrom(fd, buf, n, addr, len); }
    let idx = osmSockIdx(fd);
    if idx < 0 || !osmIsDgram(idx) { return c_recv(fd, buf, n, flags); }
    osmUdpRecv(idx, buf, n, addr, len)
}

fn c_send(i32 fd, *u8 buf, int n, i32 flags) : int unsafe {
    if osmIsInit(fd) { return osmInitSend(fd, buf, n); }
    let idx = osmSockIdx(fd);
    if idx < 0 { return int(osmSetErr(9)); }
    if osmIsDgram(idx) { return c_sendto(fd, buf, n, flags, mem.null<u8>(), u32(0)); }
    let ep = osmNetEp();
    if ep < 0 { return int(osmSetErr(ERR_NETDOWN)); }
    let st = osmNetSt();
    osmNetLock();
    let nid = st[0].socks[idx].netId;
    osmNetUnlock();
    if nid <= 0 { return int(osmSetErr(9)); }
    if n <= 0 { return 0; }
    let chunk = n < OSM_NET_BYTES_MAX ? n : OSM_NET_BYTES_MAX;
    let len = osmNetPutBytes(buf, chunk);
    var [8]int w = [0; 8];
    w[0] = nid;
    w[1] = chunk;
    var [8]int mr = [0; 8];
    let rc = osmNetCall(ep, OSM_NET_SOCK_SEND, w, len, ref mr);
    if rc < 0 {
        if rc == -11 { return int(osmSetErr(EAGAIN)); }
        return int(osmSetErr(ERR_CONNRESET));
    }
    rc
}

fn c_recv(i32 fd, *u8 buf, int n, i32 flags) : int unsafe {
    if osmIsInit(fd) { return osmInitRecv(fd, buf, n); }
    let idx = osmSockIdx(fd);
    if idx < 0 { return int(osmSetErr(9)); }
    if osmIsDgram(idx) { return osmUdpRecv(idx, buf, n, mem.null<u8>(), mem.null<u32>()); }
    let ep = osmNetEp();
    if ep < 0 { return int(osmSetErr(ERR_NETDOWN)); }
    let st = osmNetSt();
    osmNetLock();
    let nid = st[0].socks[idx].netId;
    let nb = st[0].socks[idx].nonBlock;
    osmNetUnlock();
    if nid <= 0 { return int(osmSetErr(9)); }
    let maxLen = n < OSM_NET_BYTES_MAX ? n : OSM_NET_BYTES_MAX;
    var [8]int w = [0; 8];
    w[0] = nid;
    w[1] = maxLen;
    w[2] = nb != 0 ? 0 : 100;
    var [8]int mr = [0; 8];
    let rc = osmNetCall(ep, OSM_NET_SOCK_RECV, w, 3, ref mr);
    if rc < 0 {
        if rc == -11 { return int(osmSetErr(EAGAIN)); }
        return int(osmSetErr(ERR_CONNRESET));
    }
    if rc > 0 {
        let src = core.bitcast<*u8>(osmNetIpcBuf() + OSM_NET_BYTES_AT);
        core.memcpy(buf, src, rc);
    }
    rc
}

fn refuseFast(i32 fd) {}
fn sockInit(i32 fd) {}

fn setNonBlocking(i32 fd) unsafe {
    if osmIsInit(fd) {
        osmInitNonBlock(fd, true);
        return;
    }
    let idx = osmSockIdx(fd);
    if idx < 0 { return; }
    let st = osmNetSt();
    osmNetLock();
    st[0].socks[idx].nonBlock = 1;
    osmNetUnlock();
}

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

// a datagram a call: netd has no batch call yet
fn dgRecv(i32 fd, ref Datagrams b, *SockBox sb) : int unsafe { dgRecvLoop(fd, ref b) }
fn dgSend(i32 fd, view Datagrams b, int from, *SockBox sb) : int unsafe { dgSendLoop(fd, b, from, sb[0].family) }

// no UDP GRO here
fn udpSetGro(i32 fd, bool on) : bool { false }
