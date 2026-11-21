// utun devices on macOS: a PF_SYSTEM control socket connected to the
// com.apple.net.utun_control kernel control. Each packet travels behind a
// 4-byte address family (AF_INET or AF_INET6, big-endian), which read and
// write strip and add unless packetInfo is set.

@cname("connect") extern c fn c_connect(i32 fd, *u8 addr, u32 len) : i32;
@cname("getsockopt") extern c fn c_getsockopt(i32 fd, i32 level, i32 name, *u8 val, *u32 len) : i32;

// struct ifreq: ifr_name[16], then a 16-byte union
const IFREQ_SIZE = 32;

const PF_SYSTEM = 32;
const AF_SYS_CONTROL = 2;
const SYSPROTO_CONTROL = 2;
const UTUN_OPT_IFNAME = 2;
const AF_INET6 = 30;
const UTUN_CONTROL = "com.apple.net.utun_control";

// Socket ioctls (sys/sockio.h), built from the ifreq's 32 bytes:
// SIOCSIFFLAGS _IOW('i', 16), SIOCGIFFLAGS _IOWR('i', 17), SIOCAIFADDR
// _IOW('i', 26, struct ifaliasreq), SIOCGIFMTU _IOWR('i', 51),
// SIOCSIFMTU _IOW('i', 52).
const SIOCSIFFLAGS = 2149607696;    // 0x80206910
const SIOCGIFFLAGS = 3223349521;    // 0xc0206911
const SIOCAIFADDR = 2151704858;     // 0x8040691a
const SIOCGIFMTU = 3223349555;      // 0xc0206933
const SIOCSIFMTU = 2149607732;      // 0x80206934

// CTLIOCGINFO is _IOWR('N', 3, struct ctl_info): ctl_id u32, ctl_name[96].
fn ctliocginfo() : u64 { iowr(78, 3, 100) }

// openTun connects a utun device: opts.name "utunN" asks for that unit,
// "" for the next free one. TAP is not available on macOS.
fn openTun(TunOptions opts = {}) : Tun ! SysError unsafe {
    if opts.kind == .Tap { return sysErr("openTun: macOS has utun (TUN) devices only, no TAP", EINVAL); }
    var unit = 0;
    if opts.name.len() > 0 {
        if !opts.name.startsWith("utun") || opts.name.len() == 4 { return sysErr("openTun: \"{opts.name}\" is not a utunN name", EINVAL); }
        let n = opts.name.sub(4, opts.name.len()).parseInt();
        if n.isErr() { return sysErr("openTun: \"{opts.name}\" is not a utunN name", EINVAL); }
        let k = n.or(0);
        if k < 0 || k > 65534 { return sysErr("openTun: \"{opts.name}\" is not a utunN name", EINVAL); }
        unit = k + 1;
    }
    let fd = c_socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
    if fd < 0 { return lastError("socket(PF_SYSTEM)"); }
    let r = utunConnect(fd, unit, opts.nonBlocking);
    if r.isErr() { c_close(fd); }
    let name = r?;
    Tun { fd: fd, ifname: name, header: !opts.packetInfo }
}

fn utunConnect(i32 fd, int unit, bool nonBlocking) : str ! SysError unsafe {
    c_fcntl(fd, F_SETFD, FD_CLOEXEC);
    var [13]u64 info;
    let ci = mem.cast<u8>(mem.addr(info));
    memset(ci, 0, 104);
    memcpy(mem.offset(ci, 4), UTUN_CONTROL.cstr(), UTUN_CONTROL.len());
    if c_ioctl(fd, ctliocginfo(), ci) < 0 { return lastError("ioctl(CTLIOCGINFO)"); }
    // struct sockaddr_ctl: sc_len, sc_family, ss_sysaddr (u16), sc_id, sc_unit, sc_reserved[5]
    var [4]u64 sc;
    let sa = mem.cast<u8>(mem.addr(sc));
    memset(sa, 0, 32);
    sa[0] = 32;
    sa[1] = u8(PF_SYSTEM);
    mem.cast<u16>(mem.offset(sa, 2))[0] = u16(AF_SYS_CONTROL);
    mem.cast<u32>(mem.offset(sa, 4))[0] = mem.cast<u32>(ci)[0];
    mem.cast<u32>(mem.offset(sa, 8))[0] = u32.wrap(unit);
    if c_connect(fd, sa, 32) < 0 { return lastError("connect(utun)"); }
    var [4]u64 nb;
    let np = mem.cast<u8>(mem.addr(nb));
    memset(np, 0, 32);
    var u32 len = 32;
    if c_getsockopt(fd, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, np, mem.addr(len)) < 0 { return lastError("getsockopt(UTUN_OPT_IFNAME)"); }
    np[31] = 0;
    if nonBlocking { setNonBlocking(fd, true)?; }
    cstrAt(np)
}

// struct iovec: iov_base, iov_len
fn setIov(*u8 iov, int i, *u8 p, int n) unsafe {
    mem.cast<*u8>(mem.offset(iov, i * 16))[0] = p;
    mem.cast<int>(mem.offset(iov, i * 16 + 8))[0] = n;
}

fn tunRead(i32 fd, bool header, *u8 p, int n) : int unsafe {
    if !header { return readRetry(fd, p, n); }
    var u32 fam = 0;
    var [4]u64 iov;
    let v = mem.cast<u8>(mem.addr(iov));
    setIov(v, 0, mem.cast<u8>(mem.addr(fam)), 4);
    setIov(v, 1, p, n);
    loop {
        let r = c_readv(fd, v, 2);
        if r >= 0 { return r < 4 ? 0 : r - 4; }
        if errno() != EINTR { return -1; }
    }
}

fn tunWrite(i32 fd, bool header, *u8 p, int n) : int unsafe {
    if !header {
        loop {
            let w = c_write(fd, p, n);
            if w >= 0 || errno() != EINTR { return w; }
        }
    }
    // the family, big-endian, from the IP version nibble
    var [4]u8 fam;
    fam[0] = 0;
    fam[1] = 0;
    fam[2] = 0;
    fam[3] = n > 0 && (p[0] >> 4) == 6 ? u8(AF_INET6) : u8(AF_INET);
    var [4]u64 iov;
    let v = mem.cast<u8>(mem.addr(iov));
    setIov(v, 0, mem.cast<u8>(mem.addr(fam)), 4);
    setIov(v, 1, p, n);
    loop {
        let w = c_writev(fd, v, 2);
        if w >= 0 { return w < 4 ? 0 : w - 4; }
        if errno() != EINTR { return -1; }
    }
}

// sockaddr_in: sin_len, sin_family, sin_port, sin_addr, sin_zero
fn putSockaddrIn(*u8 sa, u32 addr) unsafe {
    sa[0] = 16;
    sa[1] = u8(AF_INET);
    putIpv4(mem.offset(sa, 4), addr);
}

// setInterfaceAddress gives an interface an IPv4 address and prefix
// length with SIOCAIFADDR. A utun is point to point: its destination is
// set to the address itself, as `ifconfig utunN A A` does; routes to the
// rest of the prefix are the caller's (route add).
fn setInterfaceAddress(str name, str ip, int prefix) : void ! SysError unsafe {
    let addr = parseIpv4(ip)?;
    if prefix < 0 || prefix > 32 { return sysErr("SIOCAIFADDR: prefix /{prefix} out of range", EINVAL); }
    // struct ifaliasreq: ifra_name[16], ifra_addr, ifra_broadaddr, ifra_mask
    var [8]u64 raw;
    let p = mem.cast<u8>(mem.addr(raw));
    ifreqInit(p, name, "SIOCAIFADDR")?;
    putSockaddrIn(mem.offset(p, 16), addr);
    putSockaddrIn(mem.offset(p, 32), addr);
    putSockaddrIn(mem.offset(p, 48), prefixMask(prefix));
    ifreqIoctl(p, name, SIOCAIFADDR, "ioctl(SIOCAIFADDR)")?;
}
