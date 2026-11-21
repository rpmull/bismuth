// net numbers for Linux.

const SO_SNDBUF = 7;
const SO_RCVBUF = 8;
const SOL_SOCKET = 1;
const SO_REUSEADDR = 2;
const MSG_NOSIGNAL = 16384;
// struct addrinfo: flags, family, socktype, protocol, addrlen, ai_addr at 24
const AI_ADDR_OFF = 24;

fn sockInit(i32 fd) {}

const AF_INET6 = 10;
const SO_ERROR = 4;
const SO_BROADCAST = 6;
const SO_KEEPALIVE = 9;
const IPV6_V6ONLY = 26;
const EAGAIN = 11;
const EINTR = 4;
const EINPROGRESS = 115;
const O_NONBLOCK = 2048;
const SA_FAMILY_BYTE = false;

// socket options (sockopt.bi)
const SO_REUSEPORT = 15;
const SO_LINGER = 13;
const SO_BINDTODEVICE = 25;
const TCP_KEEPIDLE = 4;
const TCP_KEEPINTVL = 5;
const TCP_KEEPCNT = 6;
const IP_TTL = 2;
const IPV6_UNICAST_HOPS = 16;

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

// bindDevice limits a socket to one interface (SO_BINDTODEVICE).
fn bindDevice(i32 fd, i32 family, str name) : void ! NetError unsafe {
    if fd < 0 { return NetError.Closed; }
    if c_setsockopt(fd, SOL_SOCKET, SO_BINDTODEVICE, name.cstr(), u32.wrap(name.len + 1)) != 0 {
        return NetError.Io("cannot bind to device {name} (error {sockErr()})");
    }
}
