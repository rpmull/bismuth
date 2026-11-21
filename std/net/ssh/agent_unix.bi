// ssh-agent on Linux and macOS: a Unix stream socket. The sockaddr_un
// layout and send flags are in agent_linux.bi and agent_darwin.bi.

@cname("socket") extern c fn agentSocket(i32 domain, i32 kind, i32 proto) : i32;
@cname("connect") extern c fn agentConnect(i32 fd, *u8 addr, u32 len) : i32;
@cname("send") extern c fn agentSend(i32 fd, *u8 buf, int n, i32 flags) : int;
@cname("recv") extern c fn agentRecv(i32 fd, *u8 buf, int n, i32 flags) : int;
@cname("close") extern c fn agentCloseFd(i32 fd) : i32;
@cname("setsockopt") extern c fn agentSetsockopt(i32 fd, i32 level, i32 name, *u8 val, u32 len) : i32;

fn defaultAgentPath() : str { os.env("SSH_AUTH_SOCK") ?? "" }

// agentOpen connects to the socket at path; -1 on failure.
fn agentOpen(view str path) : int unsafe {
    if path.len() >= 100 { return -1; }
    let fd = agentSocket(1, 1, 0);
    if fd < 0 { return -1; }
    agentSockInit(fd);
    var [112]u8 sa;
    let sp = mem.cast<u8>(mem.addr(sa));
    core.memset(sp, 0, 112);
    let pathOff = sunSetFamily(sp, path.len());
    core.memcpy(mem.offset(sp, pathOff), path.cstr(), path.len());
    if agentConnect(fd, sp, u32.wrap(pathOff + path.len() + 1)) != 0 {
        agentCloseFd(fd);
        return -1;
    }
    int(fd)
}

fn agentWrite(int h, *u8 p, int n) : bool unsafe {
    var off = 0;
    while off < n {
        let w = agentSend(i32.wrap(h), mem.offset(p, off), n - off, AGENT_SEND_FLAGS);
        if w <= 0 { return false; }
        off += w;
    }
    true
}

fn agentRead(int h, *u8 p, int n) : bool unsafe {
    var off = 0;
    while off < n {
        let r = agentRecv(i32.wrap(h), mem.offset(p, off), n - off, 0);
        if r <= 0 { return false; }
        off += r;
    }
    true
}

fn agentClose(int h) unsafe { agentCloseFd(i32.wrap(h)); }
