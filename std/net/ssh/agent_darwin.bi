// ssh-agent's socket address on macOS: sockaddr_un starts with its length
// and an 8-bit family; SO_NOSIGPIPE stands in for MSG_NOSIGNAL.

const AGENT_SEND_FLAGS = 0;

fn agentSockInit(i32 fd) unsafe {
    var i32 one = 1;
    agentSetsockopt(fd, 65535, 4130, mem.cast<u8>(mem.addr(one)), 4);
}

// sunSetFamily writes sun_len and AF_UNIX and returns where the path goes.
fn sunSetFamily(*u8 sa, int pathLen) : int unsafe {
    sa[0] = u8.wrap(2 + pathLen + 1);
    sa[1] = 1;
    2
}
