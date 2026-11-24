// net on Windows: Winsock 2 (ws2_32.dll). A SOCKET is a 64-bit handle; its
// value fits in the i32 descriptors the rest of net uses (Windows keeps
// handle values below 2^31), with INVALID_SOCKET as -1.

@link("ws2_32") extern c fn WSAStartup(u16 version, *u8 data) : i32;
@link("ws2_32") extern c fn WSAPoll(*u8 fds, u32 n, i32 timeout) : i32;
@link("ws2_32") @cname("socket") extern c fn wsSocket(i32 af, i32 kind, i32 proto) : u64;
@link("ws2_32") @cname("bind") extern c fn wsBind(u64 s, *u8 addr, i32 len) : i32;
@link("ws2_32") @cname("listen") extern c fn wsListen(u64 s, i32 backlog) : i32;
@link("ws2_32") @cname("accept") extern c fn wsAccept(u64 s, *u8 addr, *i32 len) : u64;
@link("ws2_32") @cname("connect") extern c fn wsConnect(u64 s, *u8 addr, i32 len) : i32;
@link("ws2_32") @cname("send") extern c fn wsSend(u64 s, *u8 buf, i32 n, i32 flags) : i32;
@link("ws2_32") @cname("recv") extern c fn wsRecv(u64 s, *u8 buf, i32 n, i32 flags) : i32;
@link("ws2_32") @cname("sendto") extern c fn wsSendto(u64 s, *u8 buf, i32 n, i32 flags, *u8 addr, i32 len) : i32;
@link("ws2_32") @cname("recvfrom") extern c fn wsRecvfrom(u64 s, *u8 buf, i32 n, i32 flags, *u8 addr, *i32 len) : i32;
@link("ws2_32") @cname("closesocket") extern c fn wsClose(u64 s) : i32;
@link("ws2_32") @cname("setsockopt") extern c fn wsSetsockopt(u64 s, i32 level, i32 name, *u8 val, i32 len) : i32;
@link("ws2_32") @cname("getsockname") extern c fn wsGetsockname(u64 s, *u8 addr, *i32 len) : i32;
@link("ws2_32") @cname("getaddrinfo") extern c fn wsGetaddrinfo(*u8 host, *u8 port, *u8 hints, *u8 res) : i32;
@link("ws2_32") @cname("freeaddrinfo") extern c fn c_freeaddrinfo(*u8 res);

const SO_SNDBUF = 4097;
const SO_RCVBUF = 4098;
const SOL_SOCKET = 65535;
// SO_EXCLUSIVEADDRUSE: Windows already rebinds ports in TIME_WAIT, which is
// what SO_REUSEADDR asks for elsewhere; its own SO_REUSEADDR would let a
// second server take a port in use.
const SO_REUSEADDR = -5;
const MSG_NOSIGNAL = 0;
// struct addrinfo: flags, family, socktype, protocol, size_t addrlen,
// canonname, ai_addr at 32
const AI_ADDR_OFF = 32;
// WSAPOLLFD: SOCKET fd, i16 events, i16 revents (padded to 16)
const POLLFD_SIZE = 16;

// wsReady starts Winsock once (WSAStartup counts its calls, so a race
// between two first callers is harmless).
fn wsReady() unsafe {
    let st = mem.cast<int>(core.static<[1]int>("net.wsa"));
    if st[0] != 0 { return; }
    var [52]int data; // WSADATA (408 bytes on x64)
    WSAStartup(514, mem.cast<u8>(mem.addr(data))); // version 2.2
    st[0] = 1;
}

fn sockFd(u64 s) : i32 { int.wrap(s) == -1 ? -1 : i32.wrap(int.wrap(s)) }
fn sockH(i32 fd) : u64 { u64.wrap(int(fd)) }
fn ioLen(int n) : i32 { i32.wrap(n < 1073741824 ? n : 1073741824) }

fn sockInit(i32 fd) {}

@link("ws2_32") extern c fn WSAIoctl(u64 s, u32 code, *u8 inBuf, u32 inLen, *u8 outBuf, u32 outLen, *u32 got, *u8 ov, *u8 done) : i32;

// refuseFast makes a connect that is refused fail at once: Windows answers
// a refused SYN by sending it again, twice, so the failure takes 2 s.
// SIO_TCP_INITIAL_RTO (Windows 8 and later) with
// TCP_INITIAL_RTO_NO_SYN_RETRANSMISSIONS; best effort.
fn refuseFast(i32 fd) unsafe {
    var [4]u8 p;           // TCP_INITIAL_RTO_PARAMETERS: u16 Rtt, u8 MaxSynRetransmissions
    p[0] = 255;            // Rtt: TCP_INITIAL_RTO_UNSPECIFIED_RTT
    p[1] = 255;
    p[2] = 254;            // TCP_INITIAL_RTO_NO_SYN_RETRANSMISSIONS
    p[3] = 0;
    var u32 got = 0;
    WSAIoctl(sockH(fd), u32(0x98000011), mem.cast<u8>(mem.addr(p)), 4, mem.null<u8>(), 0, mem.addr(got), mem.null<u8>(), mem.null<u8>());
}

fn c_socket(i32 domain, i32 kind, i32 proto) : i32 unsafe {
    wsReady();
    sockFd(wsSocket(domain, kind, proto))
}

fn c_bind(i32 fd, *u8 addr, u32 len) : i32 unsafe { wsBind(sockH(fd), addr, i32.wrap(int(len))) }
fn c_listen(i32 fd, i32 backlog) : i32 unsafe { wsListen(sockH(fd), backlog) }
fn c_accept(i32 fd, *u8 addr, *u32 len) : i32 unsafe { sockFd(wsAccept(sockH(fd), addr, mem.cast<i32>(len))) }
fn c_connect(i32 fd, *u8 addr, u32 len) : i32 unsafe { wsConnect(sockH(fd), addr, i32.wrap(int(len))) }
fn c_send(i32 fd, *u8 buf, int n, i32 flags) : int unsafe { int(wsSend(sockH(fd), buf, ioLen(n), flags)) }
fn c_recv(i32 fd, *u8 buf, int n, i32 flags) : int unsafe { int(wsRecv(sockH(fd), buf, ioLen(n), flags)) }

fn c_sendto(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, u32 len) : int unsafe {
    int(wsSendto(sockH(fd), buf, ioLen(n), flags, addr, i32.wrap(int(len))))
}

fn c_recvfrom(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, *u32 len) : int unsafe {
    int(wsRecvfrom(sockH(fd), buf, ioLen(n), flags, addr, mem.cast<i32>(len)))
}

// c_close closes a socket, first waking any task waiting on it.
fn c_close(i32 fd) : i32 unsafe {
    core.pollClose(int(fd));
    wsClose(sockH(fd))
}

fn c_setsockopt(i32 fd, i32 level, i32 name, *u8 val, u32 len) : i32 unsafe {
    wsSetsockopt(sockH(fd), level, name, val, i32.wrap(int(len)))
}

fn c_getsockname(i32 fd, *u8 addr, *u32 len) : i32 unsafe { wsGetsockname(sockH(fd), addr, mem.cast<i32>(len)) }

fn c_getaddrinfo(*u8 host, *u8 port, *u8 hints, *u8 res) : i32 unsafe {
    wsReady();
    wsGetaddrinfo(host, port, hints, res)
}

fn c_poll(*u8 fds, u64 n, i32 timeout) : i32 unsafe { WSAPoll(fds, u32.wrap(n), timeout) }

fn pollSet(*u8 fds, int i, i32 fd) unsafe {
    let p = mem.offset(fds, i * POLLFD_SIZE);
    mem.cast<u64>(p)[0] = sockH(fd);
    mem.cast<i16>(mem.offset(p, 8))[0] = 256; // POLLRDNORM
    mem.cast<i16>(mem.offset(p, 10))[0] = 0;
}

fn pollReady(*u8 fds, int i) : bool unsafe { mem.cast<i16>(mem.offset(fds, i * POLLFD_SIZE + 10))[0] != 0 }

@link("ws2_32") extern c fn WSAGetLastError() : i32;
@link("ws2_32") @cname("ioctlsocket") extern c fn wsIoctlsocket(u64 s, i32 cmd, *u32 arg) : i32;
@link("ws2_32") @cname("getsockopt") extern c fn wsGetsockopt(u64 s, i32 level, i32 name, *u8 val, *i32 len) : i32;
@link("ws2_32") @cname("getpeername") extern c fn wsGetpeername(u64 s, *u8 addr, *i32 len) : i32;
@link("ws2_32") @cname("shutdown") extern c fn wsShutdown(u64 s, i32 how) : i32;

const AF_INET6 = 23;
const SO_ERROR = 4103;
const SO_BROADCAST = 32;
const SO_KEEPALIVE = 8;
const IPV6_V6ONLY = 27;
const WSAEWOULDBLOCK = 10035;
const WSAEINPROGRESS = 10036;
// what a connect can fail with (connectError); Windows has no EPERM
const ERR_PERM = -1;
const ERR_ACCES = 10013;
const ERR_AFNOSUPPORT = 10047;
const ERR_ADDRINUSE = 10048;
const ERR_ADDRNOTAVAIL = 10049;
const ERR_NETDOWN = 10050;
const ERR_NETUNREACH = 10051;
const ERR_CONNRESET = 10054;
const ERR_TIMEDOUT = 10060;
const ERR_CONNREFUSED = 10061;
const ERR_HOSTDOWN = 10064;
const ERR_HOSTUNREACH = 10065;
const POLLRDNORM = 256;
const POLLWRNORM = 16;

fn c_getsockopt(i32 fd, i32 level, i32 name, *u8 val, *u32 len) : i32 unsafe {
    wsGetsockopt(sockH(fd), level, name, val, mem.cast<i32>(len))
}

fn c_getpeername(i32 fd, *u8 addr, *u32 len) : i32 unsafe { wsGetpeername(sockH(fd), addr, mem.cast<i32>(len)) }
fn c_shutdown(i32 fd, i32 how) : i32 unsafe { wsShutdown(sockH(fd), how) }

fn pollSetEv(*u8 fds, int i, i32 fd, bool write) unsafe {
    let p = mem.offset(fds, i * POLLFD_SIZE);
    mem.cast<u64>(p)[0] = sockH(fd);
    mem.cast<i16>(mem.offset(p, 8))[0] = write ? i16(POLLWRNORM) : i16(POLLRDNORM);
    mem.cast<i16>(mem.offset(p, 10))[0] = 0;
}

// setNonBlocking: ioctlsocket(FIONBIO, 1)
fn setNonBlocking(i32 fd) unsafe {
    var u32 on = 1;
    wsIoctlsocket(sockH(fd), -2147195266, mem.addr(on));
}

fn sockErr() : int unsafe { int(WSAGetLastError()) }

fn errWouldBlock(int e) : bool { e == WSAEWOULDBLOCK }
fn errInProgress(int e) : bool { e == WSAEWOULDBLOCK || e == WSAEINPROGRESS }

// SOCKADDR's family is a u16, as on Linux.
fn saFamily(*u8 sa) : i32 unsafe { i32(mem.cast<u16>(sa)[0]) }
fn saSetFamily(*u8 sa, i32 family, int len) unsafe { mem.cast<u16>(sa)[0] = u16.wrap(family); }

// socket options (sockopt.bi)
const SO_REUSEPORT = -1;     // none on Windows
const SO_LINGER = 128;
const TCP_KEEPIDLE = 3;      // TCP_KEEPALIVE (Windows 10 1709 and later)
const TCP_KEEPINTVL = 17;
const TCP_KEEPCNT = 16;
const IP_TTL = 4;
const IPV6_UNICAST_HOPS = 4;

// lingerFill writes a LINGER (u16 l_onoff, u16 l_linger) and returns its
// size.
fn lingerFill(*u8 p, bool on, int secs) : u32 unsafe {
    let q = mem.cast<u16>(p);
    q[0] = on ? 1 : 0;
    q[1] = u16.wrap(secs > 65535 ? 65535 : secs);
    4
}

// lingerRead is the linger time in seconds, -1 when lingering is off.
fn lingerRead(*u8 p) : int unsafe {
    let q = mem.cast<u16>(p);
    q[0] == 0 ? -1 : int(q[1])
}

// bindDevice: Windows has no per-socket device binding by name.
fn bindDevice(i32 fd, i32 family, str name) : void ! NetError {
    NetError.Unsupported("binding a socket to a device on Windows")
}

// Datagram batches (UdpSocket.recvBatch and sendBatch): one call per
// datagram, as many as the socket takes without waiting.
fn dgRecv(i32 fd, ref Datagrams b, *SockBox sb) : int unsafe { dgRecvLoop(fd, ref b) }
// no UDP GRO here
fn udpSetGro(i32 fd, bool on) : bool { false }
fn dgSend(i32 fd, view Datagrams b, int from, *SockBox sb) : int unsafe { dgSendLoop(fd, b, from, sb[0].family) }
