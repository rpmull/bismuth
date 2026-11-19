// net numbers for macOS.

const SOL_SOCKET = 65535;
const SO_REUSEADDR = 4;
const SO_NOSIGPIPE = 4130;
const MSG_NOSIGNAL = 0;
// struct addrinfo: flags, family, socktype, protocol, addrlen, canonname, ai_addr at 32
const AI_ADDR_OFF = 32;

// sockInit: macOS has no MSG_NOSIGNAL; a write to a closed peer must
// return an error rather than raise SIGPIPE.
fn sockInit(i32 fd) -> unsafe {
    if fd < 0 { return; }
    var i32 one = 1;
    c_setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, mem.cast<u8>(mem.addr(one)), 4);
}
