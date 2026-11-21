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
