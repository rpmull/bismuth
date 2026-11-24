// net numbers for macOS.

const SO_SNDBUF = 4097;
const SO_RCVBUF = 4098;
const SOL_SOCKET = 65535;
const SO_REUSEADDR = 4;
const SO_NOSIGPIPE = 4130;
const MSG_NOSIGNAL = 0;
// struct addrinfo: flags, family, socktype, protocol, addrlen, canonname, ai_addr at 32
const AI_ADDR_OFF = 32;

// sockInit: macOS has no MSG_NOSIGNAL; a write to a closed peer must
// return an error rather than raise SIGPIPE.
fn sockInit(i32 fd) unsafe {
    if fd < 0 { return; }
    var i32 one = 1;
    c_setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, mem.cast<u8>(mem.addr(one)), 4);
}

const AF_INET6 = 30;
const SO_ERROR = 4103;
const SO_BROADCAST = 32;
const SO_KEEPALIVE = 8;
const IPV6_V6ONLY = 27;
const EAGAIN = 35;
const EINTR = 4;
const EINPROGRESS = 36;
// what a connect can fail with (connectError)
const ERR_PERM = 1;
const ERR_ACCES = 13;
const ERR_AFNOSUPPORT = 47;
const ERR_ADDRINUSE = 48;
const ERR_ADDRNOTAVAIL = 49;
const ERR_NETDOWN = 50;
const ERR_NETUNREACH = 51;
const ERR_CONNRESET = 54;
const ERR_TIMEDOUT = 60;
const ERR_CONNREFUSED = 61;
const ERR_HOSTDOWN = 64;
const ERR_HOSTUNREACH = 65;
const O_NONBLOCK = 4;
// struct sockaddr starts with sa_len, then an 8-bit sa_family
const SA_FAMILY_BYTE = true;

// socket options (sockopt.bi)
// the socket calls that move data (Linux makes them with syscall: net_linux.bi)
@cname("send") extern c fn c_send(i32 fd, *u8 buf, int n, i32 flags) : int;
@cname("recv") extern c fn c_recv(i32 fd, *u8 buf, int n, i32 flags) : int;
@cname("sendto") extern c fn c_sendto(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, u32 len) : int;
@cname("recvfrom") extern c fn c_recvfrom(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, *u32 len) : int;

@cname("if_nametoindex") extern c fn c_if_nametoindex(*u8 name) : u32;

const SO_REUSEPORT = 512;
// SO_LINGER_SEC: SO_LINGER counts in clock ticks on macOS
const SO_LINGER = 4224;
const TCP_KEEPIDLE = 16;     // TCP_KEEPALIVE
const TCP_KEEPINTVL = 257;
const TCP_KEEPCNT = 258;
const IP_TTL = 4;
const IPV6_UNICAST_HOPS = 4;
const IP_BOUND_IF = 25;
const IPV6_BOUND_IF = 125;

// lingerFill writes a struct linger (int l_onoff, int l_linger) and
// returns its size.
fn lingerFill(*u8 p, bool on, int secs) : u32 unsafe {
    let q = mem.cast<i32>(p);
    q[0] = on ? 1 : 0;
    q[1] = i32.wrap(secs);
    8
}

// lingerRead is the linger time in seconds, -1 when lingering is off.
fn lingerRead(*u8 p) : int unsafe {
    let q = mem.cast<i32>(p);
    q[0] == 0 ? -1 : int(q[1])
}

// bindDevice limits a socket to one interface (IP_BOUND_IF, or
// IPV6_BOUND_IF for IPv6 sockets, by interface index).
fn bindDevice(i32 fd, i32 family, str name) : void ! NetError unsafe {
    if fd < 0 { return NetError.Closed; }
    let idx = c_if_nametoindex(name.cstr());
    if idx == 0 { return NetError.Io("no network interface {name}"); }
    var i32 v = i32.wrap(int(idx));
    let r = family == AF_INET6
        ? c_setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, mem.cast<u8>(mem.addr(v)), 4)
        : c_setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, mem.cast<u8>(mem.addr(v)), 4);
    if r != 0 { return NetError.Io("cannot bind to device {name} (error {sockErr()})"); }
}

// Datagram batches (UdpSocket.recvBatch and sendBatch): one call per
// datagram, as many as the socket takes without waiting.
fn dgRecv(i32 fd, ref Datagrams b, *SockBox sb) : int unsafe { dgRecvLoop(fd, ref b) }
// no UDP GRO here
fn udpSetGro(i32 fd, bool on) : bool { false }
fn dgSend(i32 fd, view Datagrams b, int from, *SockBox sb) : int unsafe { dgSendLoop(fd, b, from, sb[0].family) }
