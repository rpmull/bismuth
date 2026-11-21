// ssh-agent's socket address on Linux: sockaddr_un is a u16 family and the
// path; MSG_NOSIGNAL keeps a vanished agent from raising SIGPIPE.

const AGENT_SEND_FLAGS = 16384;

fn agentSockInit(i32 fd) {}

// sunSetFamily writes AF_UNIX and returns where the path goes.
fn sunSetFamily(*u8 sa, int pathLen) : int unsafe {
    mem.cast<u16>(sa)[0] = 1;
    2
}
