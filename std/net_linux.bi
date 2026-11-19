// net numbers for Linux.

const SOL_SOCKET = 1;
const SO_REUSEADDR = 2;
const MSG_NOSIGNAL = 16384;
// struct addrinfo: flags, family, socktype, protocol, addrlen, ai_addr at 24
const AI_ADDR_OFF = 24;

fn sockInit(i32 fd) -> {}
