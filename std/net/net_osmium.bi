// Socket layer on Osmium OS (pure Bismuth stubs until the Osmium TCP/IP
// socket service is wired into std.net).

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

fn netNoSys() : i32 unsafe {
    core.errnoPtr()[0] = i32(38);
    i32(-1)
}

fn c_socket(i32 domain, i32 kind, i32 proto) : i32 unsafe { netNoSys() }
fn c_bind(i32 fd, *u8 addr, u32 len) : i32 unsafe { netNoSys() }
fn c_listen(i32 fd, i32 backlog) : i32 unsafe { netNoSys() }
fn c_accept(i32 fd, *u8 addr, *u32 len) : i32 unsafe { netNoSys() }
fn c_connect(i32 fd, *u8 addr, u32 len) : i32 unsafe { netNoSys() }
fn c_close(i32 fd) : i32 { i32(0) }
fn c_setsockopt(i32 fd, i32 level, i32 name, *u8 val, u32 len) : i32 unsafe { netNoSys() }
fn c_getsockopt(i32 fd, i32 level, i32 name, *u8 val, *u32 len) : i32 unsafe { netNoSys() }
fn c_getaddrinfo(*u8 host, *u8 port, *u8 hints, *u8 res) : i32 unsafe { netNoSys() }
fn c_freeaddrinfo(*u8 res) {}
fn c_poll(*u8 fds, u64 n, i32 timeout) : i32 unsafe { netNoSys() }
fn c_getsockname(i32 fd, *u8 addr, *u32 len) : i32 unsafe { netNoSys() }
fn c_getpeername(i32 fd, *u8 addr, *u32 len) : i32 unsafe { netNoSys() }
fn c_shutdown(i32 fd, i32 how) : i32 unsafe { netNoSys() }
fn c_sendto(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, u32 len) : int unsafe { int(netNoSys()) }
fn c_recvfrom(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, *u32 len) : int unsafe { int(netNoSys()) }
fn c_send(i32 fd, *u8 buf, int n, i32 flags) : int unsafe { int(netNoSys()) }
fn c_recv(i32 fd, *u8 buf, int n, i32 flags) : int unsafe { int(netNoSys()) }

fn refuseFast(i32 fd) {}
fn sockInit(i32 fd) {}
fn setNonBlocking(i32 fd) {}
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
    NetError.Io("bindDevice not supported on Osmium")
}

fn dgRecv(i32 fd, ref Datagrams b, *SockBox sb) : int { -1 }
fn dgSend(i32 fd, view Datagrams b, int from, *SockBox sb) : int { -1 }
