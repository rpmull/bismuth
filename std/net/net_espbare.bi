// net on an ESP32 that runs the program alone: there is no network stack,
// and every call fails with "the network is down". The radio's software is
// part of ESP-IDF: bic build --library links with it (docs/esp32.md).

const SOL_SOCKET = 1;
const SO_REUSEADDR = 2;
const SO_ERROR = 4;
const SO_BROADCAST = 6;
const SO_SNDBUF = 7;
const SO_RCVBUF = 8;
const SO_KEEPALIVE = 9;
const SO_LINGER = 13;
const SO_REUSEPORT = -1;
const SO_BINDTODEVICE = 25;
const TCP_KEEPIDLE = 4;
const TCP_KEEPINTVL = 5;
const TCP_KEEPCNT = 6;
const IP_TTL = 2;
const IPV6_UNICAST_HOPS = 16;
const IPV6_V6ONLY = 26;
const MSG_NOSIGNAL = 0;
const AF_INET6 = 10;
const POLLIN = 1;
const POLLOUT = 4;
const O_NONBLOCK = 2048;
const SA_FAMILY_BYTE = false;
const AI_ADDR_OFF = 24;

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

fn noNet() : i32 unsafe {
    core.errnoPtr()[0] = i32.wrap(ERR_NETDOWN);
    i32(-1)
}

fn c_socket(i32 domain, i32 kind, i32 proto) : i32 { noNet() }
fn c_bind(i32 fd, *u8 addr, u32 len) : i32 { noNet() }
fn c_listen(i32 fd, i32 backlog) : i32 { noNet() }
fn c_accept(i32 fd, *u8 addr, *u32 len) : i32 { noNet() }
fn c_connect(i32 fd, *u8 addr, u32 len) : i32 { noNet() }
fn closeRaw(i32 fd) : i32 { noNet() }
fn c_setsockopt(i32 fd, i32 level, i32 name, *u8 val, u32 len) : i32 { noNet() }
fn c_getsockopt(i32 fd, i32 level, i32 name, *u8 val, *u32 len) : i32 { noNet() }
fn c_getsockname(i32 fd, *u8 addr, *u32 len) : i32 { noNet() }
fn c_getpeername(i32 fd, *u8 addr, *u32 len) : i32 { noNet() }
fn c_shutdown(i32 fd, i32 how) : i32 { noNet() }
fn c_fcntl(i32 fd, i32 cmd, i32 v) : i32 { noNet() }
fn c_poll(*u8 fds, u64 n, i32 timeout) : i32 { noNet() }
fn c_send(i32 fd, *u8 buf, int n, i32 flags) : int { int(noNet()) }
fn c_recv(i32 fd, *u8 buf, int n, i32 flags) : int { int(noNet()) }
fn c_sendto(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, u32 len) : int { int(noNet()) }
fn c_recvfrom(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, *u32 len) : int { int(noNet()) }
fn c_getaddrinfo(*u8 host, *u8 port, *u8 hints, *u8 res) : i32 { noNet() }
fn c_freeaddrinfo(*u8 res) {}
