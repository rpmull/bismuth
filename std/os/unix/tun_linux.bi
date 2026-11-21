// TUN and TAP devices on Linux: /dev/net/tun and TUNSETIFF
// (Documentation/networking/tuntap.rst).

// struct ifreq: ifr_name[16], then a 24-byte union (flags, mtu, sockaddr)
const IFREQ_SIZE = 40;

// Socket ioctls (linux/sockios.h): fixed numbers, no size encoded.
const SIOCGIFFLAGS = 35091;     // 0x8913
const SIOCSIFFLAGS = 35092;     // 0x8914
const SIOCSIFADDR = 35094;      // 0x8916
const SIOCSIFNETMASK = 35100;   // 0x891c
const SIOCGIFMTU = 35105;       // 0x8921
const SIOCSIFMTU = 35106;       // 0x8922

// ifr_flags for TUNSETIFF (linux/if_tun.h)
const IFF_TUN = 1;
const IFF_TAP = 2;
const IFF_MULTI_QUEUE = 256;
const IFF_NO_PI = 4096;

// TUNSETIFF is _IOW('T', 202, int), TUNSETPERSIST 203, TUNSETOWNER 204,
// TUNSETGROUP 206.
fn tunsetiff() : u64 { iow(84, 202, 4) }
fn tunsetpersist() : u64 { iow(84, 203, 4) }
fn tunsetowner() : u64 { iow(84, 204, 4) }
fn tunsetgroup() : u64 { iow(84, 206, 4) }

// openTun creates (or attaches to) a TUN or TAP interface. It fails with
// isPermission() without CAP_NET_ADMIN, and isNotFound() when the kernel
// has no TUN driver (no /dev/net/tun, as in many containers).
fn openTun(TunOptions opts = {}) : Tun ! SysError unsafe {
    if opts.name.len() >= 16 { return sysErr("TUNSETIFF: interface name \"{opts.name}\" longer than 15 bytes", EINVAL); }
    var flags = O_RDWR | O_CLOEXEC;
    if opts.nonBlocking { flags = flags | O_NONBLOCK; }
    let fd = c_open("/dev/net/tun".cstr(), i32.wrap(flags));
    if fd < 0 { return lastError("open /dev/net/tun"); }
    var [8]u64 raw;
    let ifr = mem.cast<u8>(mem.addr(raw));
    memset(ifr, 0, 64);
    if opts.name.len() > 0 { memcpy(ifr, opts.name.cstr(), opts.name.len()); }
    var f = opts.kind == .Tun ? IFF_TUN : IFF_TAP;
    if !opts.packetInfo { f = f | IFF_NO_PI; }
    if opts.multiQueue { f = f | IFF_MULTI_QUEUE; }
    mem.cast<u16>(mem.offset(ifr, 16))[0] = u16.wrap(f);
    if c_ioctl(fd, tunsetiff(), ifr) < 0 {
        let e = errno();
        c_close(fd);
        return sysErr("ioctl(TUNSETIFF)", e);
    }
    ifr[15] = 0;
    Tun { fd: fd, ifname: cstrAt(ifr), header: false }
}

fn tunRead(i32 fd, bool header, *u8 p, int n) : int unsafe { readRetry(fd, p, n) }

fn tunWrite(i32 fd, bool header, *u8 p, int n) : int unsafe {
    loop {
        let w = c_write(fd, p, n);
        if w >= 0 || errno() != EINTR { return w; }
    }
}

impl Tun {
    // setPersist keeps the interface after the descriptor closes (Linux),
    // as `ip tuntap add` does; false removes that again.
    fn setPersist(view self, bool on) : void ! SysError unsafe {
        if c_ioctl(self.fd, tunsetpersist(), on ? 1 : 0) < 0 { return lastError("ioctl(TUNSETPERSIST)"); }
    }

    // setOwner lets user uid open a persistent interface without
    // CAP_NET_ADMIN (Linux).
    fn setOwner(view self, int uid) : void ! SysError unsafe {
        if c_ioctl(self.fd, tunsetowner(), uid) < 0 { return lastError("ioctl(TUNSETOWNER)"); }
    }

    // setGroup is setOwner for group gid.
    fn setGroup(view self, int gid) : void ! SysError unsafe {
        if c_ioctl(self.fd, tunsetgroup(), gid) < 0 { return lastError("ioctl(TUNSETGROUP)"); }
    }
}

// sockaddr_in in an ifreq's union: sin_family (u16), sin_port, sin_addr
fn putSockaddrIn(*u8 sa, u32 addr) unsafe {
    mem.cast<u16>(sa)[0] = u16(AF_INET);
    putIpv4(mem.offset(sa, 4), addr);
}

// setInterfaceAddress gives an interface an IPv4 address and prefix
// length (SIOCSIFADDR, then SIOCSIFNETMASK).
fn setInterfaceAddress(str name, str ip, int prefix) : void ! SysError unsafe {
    let addr = parseIpv4(ip)?;
    if prefix < 0 || prefix > 32 { return sysErr("SIOCSIFNETMASK: prefix /{prefix} out of range", EINVAL); }
    var [8]u64 raw;
    let p = mem.cast<u8>(mem.addr(raw));
    ifreqInit(p, name, "SIOCSIFADDR")?;
    putSockaddrIn(mem.offset(p, 16), addr);
    ifreqIoctl(p, name, SIOCSIFADDR, "ioctl(SIOCSIFADDR)")?;
    ifreqInit(p, name, "SIOCSIFNETMASK")?;
    putSockaddrIn(mem.offset(p, 16), prefixMask(prefix));
    ifreqIoctl(p, name, SIOCSIFNETMASK, "ioctl(SIOCSIFNETMASK)")?;
}
