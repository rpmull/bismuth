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
const O_NONBLOCK = 4;
// struct sockaddr starts with sa_len, then an 8-bit sa_family
const SA_FAMILY_BYTE = true;
