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
// what a connect can fail with (connectError)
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

// Datagram batches (UdpSocket.recvBatch and sendBatch) go through
// recvmmsg and sendmmsg.
//
// The calls that move data go through syscall(), as libc's wrappers
// are thread-cancellation points, and their bookkeeping (two atomic
// operations on the thread's cancel state around every call) took about
// 5% of a datagram's time in a send/receive loop. Bismuth never cancels
// threads. The numbers differ by machine, so they are looked up once.
@cname("syscall") extern c fn rawSyscall(int nr, int a, int b, int c, int d, int e, int f) : int;
@cname("uname") extern c fn netUname(*u8 buf) : i32;

// sysNos: [0] 1 once filled, then SYS_sendto, SYS_recvfrom, SYS_sendmmsg,
// SYS_recvmmsg for x86-64 or arm64
fn sysNos() : *int unsafe {
    let st = mem.cast<int>(core.static<[5]int>("net.sysnos"));
    if core.atomicLoad(st) != 0 { return st; }
    // struct utsname: six 65-byte fields, machine the fifth
    var [64]int u;
    let p = mem.cast<u8>(mem.addr(u));
    netUname(p);
    let m = mem.offset(p, 260);
    if m[0] == u8(120) && m[1] == u8(56) && m[2] == u8(54) {
        // "x86_64"
        st[1] = 44;
        st[2] = 45;
        st[3] = 307;
        st[4] = 299;
    } else {
        // arm64 (the generic table)
        st[1] = 206;
        st[2] = 207;
        st[3] = 269;
        st[4] = 243;
    }
    core.atomicStore(st, 1);
    st
}

fn c_sendto(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, u32 len) : int unsafe {
    rawSyscall(sysNos()[1], int(fd), core.bitcast<int>(buf), n, int(flags), core.bitcast<int>(addr), int(len))
}

fn c_recvfrom(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, *u32 len) : int unsafe {
    rawSyscall(sysNos()[2], int(fd), core.bitcast<int>(buf), n, int(flags), core.bitcast<int>(addr), core.bitcast<int>(len))
}

// send and recv are sendto and recvfrom without an address (neither
// machine has a system call of their own)
fn c_send(i32 fd, *u8 buf, int n, i32 flags) : int unsafe {
    rawSyscall(sysNos()[1], int(fd), core.bitcast<int>(buf), n, int(flags), 0, 0)
}

fn c_recv(i32 fd, *u8 buf, int n, i32 flags) : int unsafe {
    rawSyscall(sysNos()[2], int(fd), core.bitcast<int>(buf), n, int(flags), 0, 0)
}

// recvmmsg and sendmmsg: one system call for many datagrams.
fn c_recvmmsg(i32 fd, *u8 msgs, u32 vlen, i32 flags, *u8 timeout) : i32 unsafe {
    i32.wrap(rawSyscall(sysNos()[4], int(fd), core.bitcast<int>(msgs), int(vlen), int(flags), core.bitcast<int>(timeout), 0))
}

fn c_sendmmsg(i32 fd, *u8 msgs, u32 vlen, i32 flags) : i32 unsafe {
    i32.wrap(rawSyscall(sysNos()[3], int(fd), core.bitcast<int>(msgs), int(vlen), int(flags), 0, 0))
}

// dgHeader fills slot k's struct mmsghdr: its name buffer (nameLen bytes
// used, or the room for one), one iovec of n bytes over its data.
fn dgHeader(view Datagrams b, int k, int nameLen, int n) unsafe {
    let iov = dgIov(b, k);
    mem.cast<*u8>(iov)[0] = dgData(b, k);
    mem.cast<int>(mem.offset(iov, 8))[0] = n;
    let h = dgHdr(b, k);
    mem.cast<*u8>(h)[0] = dgName(b, k);
    mem.cast<u32>(mem.offset(h, 8))[0] = u32.wrap(nameLen);
    mem.cast<*u8>(mem.offset(h, 16))[0] = iov;
    mem.cast<int>(mem.offset(h, 24))[0] = 1;
    mem.cast<int>(mem.offset(h, 32))[0] = 0;
    mem.cast<int>(mem.offset(h, 40))[0] = 0;
    mem.cast<i32>(mem.offset(h, 48))[0] = 0;
    mem.cast<u32>(mem.offset(h, 56))[0] = 0;
}

// dgRecv receives as many datagrams as are waiting into b's slots (from
// 0): their count, or -1 with the error in sockErr.
fn dgRecv(i32 fd, ref Datagrams b, *SockBox sb) : int unsafe {
    if core.atomicLoad(mem.addr(sb[0].gro)) != 0 { return dgRecvGro(fd, ref b); }
    var k = 0;
    while k < b.cap {
        dgHeader(b, k, DG_NAME, b.slotSize);
        k += 1;
    }
    let r = int(c_recvmmsg(fd, dgHdr(b, 0), u32.wrap(b.cap), 0, mem.null<u8>()));
    if r <= 0 { return -1; }
    k = 0;
    while k < r {
        let h = dgHdr(b, k);
        dgLens(b)[k] = int(mem.cast<u32>(mem.offset(h, 56))[0]);
        dgNameLens(b)[k] = int(mem.cast<u32>(mem.offset(h, 8))[0]);
        k += 1;
    }
    r
}

const UDP_GRO = 104;
// a GRO buffer: the largest UDP datagram, which a coalesced run fits in
const GRO_SIZE = 65536;
// GRO buffers a batch receives into at most
const GRO_MSGS = 32;

// udpSetGro turns UDP GRO on or off for fd: false when the kernel has
// none (before 5.0).
fn udpSetGro(i32 fd, bool on) : bool unsafe {
    var i32 v = on ? 1 : 0;
    c_setsockopt(fd, i32(SOL_UDP), i32(UDP_GRO), mem.cast<u8>(mem.addr(v)), 4) == 0
}

// the regions of a batch's GRO buffers: groCap buffers, then a name, a
// header, an iovec and a control buffer for each
fn groData(view Datagrams b, int m) : *u8 unsafe { mem.offset(b.gro, m * GRO_SIZE) }
fn groName(view Datagrams b, int m) : *u8 unsafe { mem.offset(b.gro, b.groCap * GRO_SIZE + m * DG_NAME) }
fn groHdr(view Datagrams b, int m) : *u8 unsafe { mem.offset(b.gro, b.groCap * (GRO_SIZE + DG_NAME) + m * DG_HDR) }
fn groIov(view Datagrams b, int m) : *u8 unsafe { mem.offset(b.gro, b.groCap * (GRO_SIZE + DG_NAME + DG_HDR) + m * DG_IOV) }
fn groCtl(view Datagrams b, int m) : *u8 unsafe { mem.offset(b.gro, b.groCap * (GRO_SIZE + DG_NAME + DG_HDR + DG_IOV) + m * DG_CTL) }

// dgRecvGro is dgRecv on a socket with UDP GRO on: recvmmsg fills the
// batch's GRO buffers, each with one datagram or a coalesced run of them
// (all of one size but the last, which may be shorter, the size in a
// UDP_GRO control message), and the runs are cut back into datagrams in
// b's slots. What does not fit waits in the GRO buffers for the next
// call, which hands it out before receiving more.
fn dgRecvGro(i32 fd, ref Datagrams b) : int unsafe {
    var k = groDrain(ref b, 0);
    if k == b.cap { return k; }
    if mem.isNull(b.gro) {
        b.groCap = min(b.cap, GRO_MSGS);
        b.gro = mem.allocZeroed<u8>(b.groCap * (GRO_SIZE + DG_NAME + DG_HDR + DG_IOV + DG_CTL));
    }
    // a buffer gives at least one datagram: ask for no more than fit
    let want = min(b.groCap, b.cap - k);
    var m = 0;
    while m < want {
        let iov = groIov(b, m);
        mem.cast<*u8>(iov)[0] = groData(b, m);
        mem.cast<int>(mem.offset(iov, 8))[0] = GRO_SIZE;
        let h = groHdr(b, m);
        mem.cast<*u8>(h)[0] = groName(b, m);
        mem.cast<u32>(mem.offset(h, 8))[0] = u32(DG_NAME);
        mem.cast<*u8>(mem.offset(h, 16))[0] = iov;
        mem.cast<int>(mem.offset(h, 24))[0] = 1;
        mem.cast<*u8>(mem.offset(h, 32))[0] = groCtl(b, m);
        mem.cast<int>(mem.offset(h, 40))[0] = 24;
        mem.cast<i32>(mem.offset(h, 48))[0] = 0;
        mem.cast<u32>(mem.offset(h, 56))[0] = 0;
        m += 1;
    }
    let r = int(c_recvmmsg(fd, groHdr(b, 0), u32.wrap(want), 0, mem.null<u8>()));
    if r <= 0 { return k > 0 ? k : -1; }
    // each buffer's segment size, kept in its control buffer's spare word
    m = 0;
    while m < r {
        let h = groHdr(b, m);
        let len = int(mem.cast<u32>(mem.offset(h, 56))[0]);
        var seg = len;
        let ctl = groCtl(b, m);
        // struct cmsghdr: size_t len, int level, int type; then the int
        if mem.cast<int>(mem.offset(h, 40))[0] >= 20 && mem.cast<i32>(mem.offset(ctl, 8))[0] == i32(SOL_UDP) &&
            mem.cast<i32>(mem.offset(ctl, 12))[0] == i32(UDP_GRO) {
            let g = int(mem.cast<i32>(mem.offset(ctl, 16))[0]);
            if g > 0 && g < len { seg = g; }
        }
        mem.cast<int>(mem.offset(ctl, 24))[0] = seg;
        m += 1;
    }
    b.groN = r;
    b.groAt = 0;
    b.groOff = 0;
    groDrain(ref b, k)
}

// groDrain hands out the datagrams waiting in b's GRO buffers into its
// slots from k on, while there is room, and returns the next free slot.
fn groDrain(ref Datagrams b, int k0) : int unsafe {
    var k = k0;
    while b.groAt < b.groN && k < b.cap {
        let m = b.groAt;
        let h = groHdr(b, m);
        let len = int(mem.cast<u32>(mem.offset(h, 56))[0]);
        let seg = mem.cast<int>(mem.offset(groCtl(b, m), 24))[0];
        let n = min(seg, len - b.groOff);
        let keep = n > b.slotSize ? b.slotSize : n;
        if keep > 0 { core.memcpy(dgData(b, k), mem.offset(groData(b, m), b.groOff), keep); }
        dgLens(b)[k] = keep;
        let nl = int(mem.cast<u32>(mem.offset(h, 8))[0]);
        core.memcpy(dgName(b, k), groName(b, m), nl);
        dgNameLens(b)[k] = nl;
        k += 1;
        b.groOff += n;
        if n <= 0 || b.groOff >= len {
            b.groAt += 1;
            b.groOff = 0;
        }
    }
    k
}

// dgSend sends b's datagrams from `from` on, as far as the socket takes
// them, each to its address (made IPv4-mapped for an IPv6 socket): how
// many went, or -1 with the error in sockErr. Runs of datagrams to one
// address, of one size (the last may be shorter), go as one UDP GSO
// message (UDP_SEGMENT: the kernel cuts it up after one trip through the
// stack) unless the socket's kernel or route refused that once (sb.gsoOff).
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
        dgHeader(b, k, nl, dgLens(b)[k]);
        k += 1;
    }
    if core.atomicLoad(mem.addr(sb[0].gsoOff)) == 0 && b.n - from > 1 {
        let r = dgSendGso(fd, b, from);
        if r != -2 { return r; }
        core.atomicStore(mem.addr(sb[0].gsoOff), 1);
        // the headers dgSendGso changed, back to one per datagram
        k = from;
        while k < b.n {
            dgHeader(b, k, dgNameLens(b)[k], dgLens(b)[k]);
            k += 1;
        }
    }
    let r = int(c_sendmmsg(fd, dgHdr(b, from), u32.wrap(b.n - from), MSG_NOSIGNAL));
    if r <= 0 { return -1; }
    r
}

const SOL_UDP = 17;
const UDP_SEGMENT = 103;
// a GSO message: at most 64 segments of one 64 KiB datagram
const GSO_MAX_SEGS = 64;
const GSO_MAX_BYTES = 65000;

// dgSendGso is dgSend with the runs grouped: a message per run, from the
// header of the run's first datagram, its iovecs the run's (already set
// by dgHeader) and a UDP_SEGMENT control message. It returns how many
// datagrams went, -1 with the error in sockErr, or -2 when the kernel
// refuses GSO (too old, or the segments do not fit the route's MTU).
fn dgSendGso(i32 fd, view Datagrams b, int from) : int unsafe {
    // ends[m]: the datagram after message m's run (in the control slot of
    // message m's first datagram, past the control message)
    var m = 0;
    var k = from;
    while k < b.n {
        let start = k;
        let size = dgLens(b)[k];
        var total = size;
        k += 1;
        while k < b.n && k - start < GSO_MAX_SEGS && dgLens(b)[k - 1] == size && dgLens(b)[k] <= size && dgLens(b)[k] > 0 &&
            total + dgLens(b)[k] <= GSO_MAX_BYTES && sameName(b, start, k) {
            total += dgLens(b)[k];
            k += 1;
        }
        let h = dgHdr(b, start);
        let cnt = k - start;
        mem.cast<int>(mem.offset(h, 24))[0] = cnt;
        let ctl = dgCtl(b, start);
        if cnt > 1 {
            // struct cmsghdr: size_t len, int level, int type; then the u16
            mem.cast<int>(ctl)[0] = 18;
            mem.cast<i32>(mem.offset(ctl, 8))[0] = i32(SOL_UDP);
            mem.cast<i32>(mem.offset(ctl, 12))[0] = i32(UDP_SEGMENT);
            mem.cast<u16>(mem.offset(ctl, 16))[0] = u16.wrap(size);
            mem.cast<*u8>(mem.offset(h, 32))[0] = ctl;
            mem.cast<int>(mem.offset(h, 40))[0] = 24;
        }
        mem.cast<int>(mem.offset(ctl, 24))[0] = k;
        // messages go out from consecutive headers: move this one down
        if start != from + m { core.memcpy(dgHdr(b, from + m), h, DG_HDR); }
        m += 1;
    }
    let r = int(c_sendmmsg(fd, dgHdr(b, from), u32.wrap(m), MSG_NOSIGNAL));
    if r <= 0 {
        let e = sockErr();
        if e == 22 || e == 5 || e == 92 || e == 95 { return -2; }
        return -1;
    }
    // the datagram after the last message sent: walk the runs again
    var at = from;
    var i = 0;
    while i < r {
        at = mem.cast<int>(mem.offset(dgCtl(b, at), 24))[0];
        i += 1;
    }
    at - from
}

// sameName reports whether datagrams i and j go to the same address.
fn sameName(view Datagrams b, int i, int j) : bool unsafe {
    let n = dgNameLens(b)[i];
    if dgNameLens(b)[j] != n { return false; }
    let p = dgName(b, i);
    let q = dgName(b, j);
    var x = 0;
    while x < n {
        if p[x] != q[x] { return false; }
        x += 1;
    }
    true
}
