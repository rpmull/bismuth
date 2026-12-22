// net in an ESP-IDF project: lwIP's sockets, over whatever interface the
// project brought up (Wi-Fi, Ethernet, a modem). The numbers are lwIP's.

@cname("lwip_socket") extern c fn c_socket(i32 domain, i32 kind, i32 proto) : i32;
@cname("lwip_bind") extern c fn c_bind(i32 fd, *u8 addr, u32 len) : i32;
@cname("lwip_listen") extern c fn c_listen(i32 fd, i32 backlog) : i32;
@cname("lwip_accept") extern c fn c_accept(i32 fd, *u8 addr, *u32 len) : i32;
@cname("lwip_connect") extern c fn c_connect(i32 fd, *u8 addr, u32 len) : i32;
@cname("lwip_close") extern c fn closeRaw(i32 fd) : i32;
@cname("lwip_setsockopt") extern c fn c_setsockopt(i32 fd, i32 level, i32 name, *u8 val, u32 len) : i32;
@cname("lwip_getsockopt") extern c fn c_getsockopt(i32 fd, i32 level, i32 name, *u8 val, *u32 len) : i32;
@cname("lwip_getsockname") extern c fn c_getsockname(i32 fd, *u8 addr, *u32 len) : i32;
@cname("lwip_getpeername") extern c fn c_getpeername(i32 fd, *u8 addr, *u32 len) : i32;
@cname("lwip_shutdown") extern c fn c_shutdown(i32 fd, i32 how) : i32;
@cname("lwip_fcntl") extern c fn c_fcntl(i32 fd, i32 cmd, i32 v) : i32;
@cname("lwip_poll") extern c fn lwPoll(*u8 fds, u32 n, i32 timeout) : i32;
@cname("lwip_send") extern c fn lwSend(i32 fd, *u8 buf, u32 n, i32 flags) : i32;
@cname("lwip_recv") extern c fn lwRecv(i32 fd, *u8 buf, u32 n, i32 flags) : i32;
@cname("lwip_sendto") extern c fn lwSendto(i32 fd, *u8 buf, u32 n, i32 flags, *u8 addr, u32 len) : i32;
@cname("lwip_recvfrom") extern c fn lwRecvfrom(i32 fd, *u8 buf, u32 n, i32 flags, *u8 addr, *u32 len) : i32;
@cname("lwip_getaddrinfo") extern c fn lwGetaddrinfo(*u8 host, *u8 port, *u32 hints, *u32 res) : i32;
@cname("lwip_freeaddrinfo") extern c fn lwFreeaddrinfo(u32 res);

const SOL_SOCKET = 0xfff;
const SO_REUSEADDR = 4;
const SO_KEEPALIVE = 8;
const SO_BROADCAST = 0x20;
const SO_LINGER = 0x80;
const SO_REUSEPORT = -1;
const SO_SNDBUF = 0x1001;
const SO_RCVBUF = 0x1002;
const SO_ERROR = 0x1007;
const SO_BINDTODEVICE = 0x100b;
const TCP_KEEPIDLE = 3;
const TCP_KEEPINTVL = 4;
const TCP_KEEPCNT = 5;
const IP_TTL = 2;
const IPV6_UNICAST_HOPS = 16;
const IPV6_V6ONLY = 27;
const MSG_NOSIGNAL = 0x20;
const AF_INET6 = 10;
// ESP-IDF's <sys/poll.h>, which its lwIP is built with
const POLLIN = 1;
const POLLOUT = 8;
const O_NONBLOCK = 0x4000;
const SA_FAMILY_BYTE = true;
// c_getaddrinfo's list is laid out as on the other systems
const AI_ADDR_OFF = 24;

// newlib's errors
const EAGAIN = 11;
const EINTR = 4;
const EINPROGRESS = 119;
const ERR_PERM = 1;
const ERR_ACCES = 13;
const ERR_AFNOSUPPORT = 106;
const ERR_ADDRINUSE = 112;
const ERR_ADDRNOTAVAIL = 125;
const ERR_NETDOWN = 115;
const ERR_NETUNREACH = 114;
const ERR_CONNRESET = 104;
const ERR_TIMEDOUT = 116;
const ERR_CONNREFUSED = 111;
const ERR_HOSTDOWN = 117;
const ERR_HOSTUNREACH = 118;

fn c_send(i32 fd, *u8 buf, int n, i32 flags) : int unsafe { int(lwSend(fd, buf, u32.wrap(n), flags)) }
fn c_recv(i32 fd, *u8 buf, int n, i32 flags) : int unsafe { int(lwRecv(fd, buf, u32.wrap(n), flags)) }
fn c_sendto(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, u32 len) : int unsafe { int(lwSendto(fd, buf, u32.wrap(n), flags, addr, len)) }
fn c_recvfrom(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, *u32 len) : int unsafe { int(lwRecvfrom(fd, buf, u32.wrap(n), flags, addr, len)) }
fn c_poll(*u8 fds, u64 n, i32 timeout) : i32 unsafe { lwPoll(fds, u32.wrap(n), timeout) }

// c_getaddrinfo is lwIP's, its list copied to nodes of 128 bytes with
// pointers as Bismuth has them: four i32 and the address's length, the
// address's pointer at 24, the next node's at 40, the address at 48.
fn c_getaddrinfo(*u8 host, *u8 port, *u8 hints, *u8 res) : i32 unsafe {
    var [8]u32 h;
    for i in 0..4 { h[i] = mem.cast<u32>(hints)[i]; }
    var u32 list = 0;
    let r = lwGetaddrinfo(host, port, mem.addr(h[0]), mem.addr(list));
    if r != 0 { return r; }
    var first = mem.null<u8>();
    var last = mem.null<u8>();
    var at = list;
    while at != 0 {
        let a = core.bitcast<*u32>(int(at));
        let n = core.calloc(1, 128);
        if mem.isNull(n) { break; }
        for i in 0..5 { mem.cast<u32>(n)[i] = a[i]; }
        let len = min(int(a[4]), 64);
        if a[5] != 0 { core.memcpy(mem.offset(n, 48), core.bitcast<*u8>(int(a[5])), len); }
        mem.cast<*u8>(mem.offset(n, AI_ADDR_OFF))[0] = mem.offset(n, 48);
        if mem.isNull(last) { first = n; } else { mem.cast<*u8>(mem.offset(last, 40))[0] = n; }
        last = n;
        at = a[7];
    }
    lwFreeaddrinfo(list);
    mem.cast<*u8>(res)[0] = first;
    0
}

fn c_freeaddrinfo(*u8 res) unsafe {
    var p = res;
    while !mem.isNull(p) {
        let next = mem.cast<*u8>(mem.offset(p, 40))[0];
        core.free(p);
        p = next;
    }
}
