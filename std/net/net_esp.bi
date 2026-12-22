// net on the ESP32 chips, what a program of its own (net_espbare.bi) and
// one in an ESP-IDF project (net_espidf.bi) share.

const POLLFD_SIZE = 8;
const SOL_UDP = 17;

fn sockInit(i32 fd) {}
fn refuseFast(i32 fd) {}

// c_close closes a socket, first waking any task waiting on it.
fn c_close(i32 fd) : i32 unsafe {
    core.pollClose(int(fd));
    closeRaw(fd)
}

fn pollSet(*u8 fds, int i, i32 fd) unsafe { pollSetEv(fds, i, fd, false); }
fn pollReady(*u8 fds, int i) : bool unsafe { mem.cast<i16>(mem.offset(fds, i * POLLFD_SIZE + 6))[0] != 0 }

fn pollSetEv(*u8 fds, int i, i32 fd, bool write) unsafe {
    let p = mem.cast<i32>(mem.offset(fds, i * POLLFD_SIZE));
    p[0] = fd;
    p[1] = write ? POLLOUT : POLLIN;
}

fn setNonBlocking(i32 fd) unsafe {
    let fl = c_fcntl(fd, 3, 0);
    c_fcntl(fd, 4, fl | i32.wrap(O_NONBLOCK));
}

fn sockErr() : int unsafe { int(core.errnoPtr()[0]) }
fn errWouldBlock(int e) : bool { e == EAGAIN || e == EINTR }
fn errInProgress(int e) : bool { e == EINPROGRESS || e == EAGAIN || e == EINTR }

fn saFamily(*u8 sa) : i32 unsafe { SA_FAMILY_BYTE ? i32(sa[1]) : i32(mem.cast<u16>(sa)[0]) }

fn saSetFamily(*u8 sa, i32 family, int len) unsafe {
    if SA_FAMILY_BYTE {
        sa[0] = u8.wrap(len);
        sa[1] = u8.wrap(family);
    } else {
        mem.cast<u16>(sa)[0] = u16.wrap(family);
    }
}

fn lingerFill(*u8 p, bool on, int secs) : u32 unsafe {
    let q = mem.cast<i32>(p);
    q[0] = on ? 1 : 0;
    q[1] = i32.wrap(secs);
    8
}

fn lingerRead(*u8 p) : int unsafe {
    let q = mem.cast<i32>(p);
    q[0] == 0 ? -1 : int(q[1])
}

fn bindDevice(i32 fd, i32 family, str name) : void ! NetError { return NetError.Unsupported("bind to a device on an ESP32"); }
fn udpSetGro(i32 fd, bool on) : bool { false }

// dgRecv receives a datagram, and those that wait after it, into b's slots
// (from 0): their count, or -1 with the error in sockErr.
fn dgRecv(i32 fd, ref Datagrams b, *SockBox sb) : int unsafe {
    var k = 0;
    while k < b.cap {
        var u32 nl = u32(DG_NAME);
        let n = c_recvfrom(fd, dgData(b, k), b.slotSize, 0, dgName(b, k), mem.addr(nl));
        if n < 0 { return k > 0 ? k : -1; }
        dgLens(b)[k] = n;
        dgNameLens(b)[k] = int(nl);
        k += 1;
    }
    k
}

// dgSend sends b's datagrams from `from` on, as far as the socket takes
// them: how many went, or -1 with the error in sockErr.
fn dgSend(i32 fd, view Datagrams b, int from, *SockBox sb) : int unsafe {
    let fam = sb[0].family;
    var k = from;
    while k < b.n {
        var nl = dgNameLens(b)[k];
        if fam == AF_INET6 && saFamily(dgName(b, k)) == AF_INET {
            let to = forFamily(addrFromRaw(dgName(b, k), nl, true, false), fam);
            core.memcpy(dgName(b, k), mem.cast<u8>(mem.addr(to.bytes)), int(to.len));
            nl = int(to.len);
            dgNameLens(b)[k] = nl;
        }
        if c_sendto(fd, dgData(b, k), dgLens(b)[k], MSG_NOSIGNAL, dgName(b, k), u32.wrap(nl)) < 0 { break; }
        k += 1;
    }
    k == from && b.n > from ? -1 : k - from
}
