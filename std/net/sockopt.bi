// Socket options: set before a socket binds, listens or connects (the
// SockOptions given to tcpListen, tcpConnect and udpBind), and read or
// changed later on a Stream, Listener or UdpSocket.
//
//   let l = net.tcpListen(":8080", 1024, { reusePort: true, recvBuffer: 1 << 20 })?;
//   let s = await net.tcpConnect("db:5432", 5.s, { keepAlive: true,
//       keepAliveParams: { idle: 30.s, interval: 5.s, count: 4 } })?;
//   s.setLinger(0.s)?;              // close resets instead of lingering
//
// The numbers that differ between systems (SO_RCVBUF, TCP_KEEPIDLE, ...),
// the linger layout (lingerFill, lingerRead) and binding to a device
// (bindDevice) are in net_linux.bi, net_darwin.bi and net_windows.bi.

// KeepAlive tunes TCP keep-alive probes. A zero field keeps the system's
// value for it.
struct KeepAlive {
    Duration idle = 0.s;        // idle time before the first probe (TCP_KEEPIDLE)
    Duration interval = 0.s;    // time between probes (TCP_KEEPINTVL)
    int count = 0;              // unanswered probes before the connection drops (TCP_KEEPCNT)
}

// SockOptions are applied to a socket before it binds, listens or
// connects. Every field has a default; the defaults are what tcpListen,
// tcpConnect and udpBind did before they took options.
struct SockOptions {
    bool? reuseAddr = null;     // SO_REUSEADDR; null: on for TCP listeners only
    bool reusePort = false;     // SO_REUSEPORT: sockets share a port (Linux, macOS; Unsupported on Windows)
    int recvBuffer = 0;         // SO_RCVBUF in bytes, 0 for the system's
    int sendBuffer = 0;         // SO_SNDBUF in bytes, 0 for the system's
    bool? v6Only = null;        // IPV6_V6ONLY on IPv6 sockets; null: dual-stack for an empty host
    bool noDelay = true;        // TCP_NODELAY on streams (Nagle's algorithm off)
    bool keepAlive = false;     // SO_KEEPALIVE on streams
    KeepAlive keepAliveParams = {}; // with keepAlive
    Duration? linger = null;    // SO_LINGER: close waits this long to send what is queued; 0.s resets
    str device = "";            // only this interface: SO_BINDTODEVICE (Linux), IP_BOUND_IF (macOS)
    str bindAddr = "";          // tcpConnect: the local "host:port" to connect from (port 0: any)
    int ttl = 0;                // IP_TTL / IPV6_UNICAST_HOPS, 0 for the system's
}

const IPPROTO_IP = 0;

fn optFailed(str name) : NetError unsafe { NetError.Io("setsockopt {name} failed (error {sockErr()})") }

fn setIntOpt(i32 fd, i32 level, i32 name, int v, str what) : void ! NetError unsafe {
    if fd < 0 { return NetError.Closed; }
    var i32 x = i32.wrap(v);
    if c_setsockopt(fd, level, name, mem.cast<u8>(mem.addr(x)), 4) != 0 { return optFailed(what); }
}

fn getIntOpt(i32 fd, i32 level, i32 name) : int ! NetError unsafe {
    if fd < 0 { return NetError.Closed; }
    var [2]i32 x;
    var u32 n = 8;
    if c_getsockopt(fd, level, name, mem.cast<u8>(mem.addr(x)), mem.addr(n)) != 0 {
        return NetError.Io("getsockopt failed (error {sockErr()})");
    }
    if n == 1 { return int(mem.cast<u8>(mem.addr(x))[0]); }
    int(x[0])
}

// setKeepAliveOn turns keep-alive on with the given probe timing.
fn setKeepAliveOn(i32 fd, view KeepAlive k) : void ! NetError {
    setIntOpt(fd, SOL_SOCKET, SO_KEEPALIVE, 1, "SO_KEEPALIVE")?;
    if k.idle.nanos > 0 { setIntOpt(fd, IPPROTO_TCP, TCP_KEEPIDLE, secsOf(k.idle), "TCP_KEEPIDLE")?; }
    if k.interval.nanos > 0 { setIntOpt(fd, IPPROTO_TCP, TCP_KEEPINTVL, secsOf(k.interval), "TCP_KEEPINTVL")?; }
    if k.count > 0 { setIntOpt(fd, IPPROTO_TCP, TCP_KEEPCNT, k.count, "TCP_KEEPCNT")?; }
}

// secsOf rounds a duration up to whole seconds (at least 1).
fn secsOf(Duration d) : int {
    let s = (d.nanos + 999999999) / 1000000000;
    s < 1 ? 1 : s
}

fn setLingerOpt(i32 fd, Duration? d) : void ! NetError unsafe {
    if fd < 0 { return NetError.Closed; }
    var [2]i32 buf;
    let p = mem.cast<u8>(mem.addr(buf));
    var n = lingerFill(p, false, 0);
    if d != null { n = lingerFill(p, true, d.nanos <= 0 ? 0 : secsOf(d)); }
    if c_setsockopt(fd, SOL_SOCKET, SO_LINGER, p, n) != 0 { return optFailed("SO_LINGER"); }
}

fn getLingerOpt(i32 fd) : Duration? ! NetError unsafe {
    if fd < 0 { return NetError.Closed; }
    var [2]i32 buf;
    var u32 n = 8;
    let p = mem.cast<u8>(mem.addr(buf));
    if c_getsockopt(fd, SOL_SOCKET, SO_LINGER, p, mem.addr(n)) != 0 { return NetError.Io("getsockopt SO_LINGER failed"); }
    let secs = lingerRead(p);
    if secs < 0 { return null; }
    Duration { nanos: secs * 1000000000 }
}

fn setTtlOpt(i32 fd, i32 family, int ttl) : void ! NetError {
    if family == AF_INET6 { return setIntOpt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS, ttl, "IPV6_UNICAST_HOPS"); }
    setIntOpt(fd, IPPROTO_IP, IP_TTL, ttl, "IP_TTL")
}

fn getTtlOpt(i32 fd, i32 family) : int ! NetError {
    if family == AF_INET6 { return getIntOpt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS); }
    getIntOpt(fd, IPPROTO_IP, IP_TTL)
}

// applyOptions sets what opts asks for on a new socket, before bind or
// connect; listener is true for tcpListen and udpBind.
fn applyOptions(i32 fd, i32 family, bool udp, bool listener, view SockOptions o) : void ! NetError {
    let reuse = o.reuseAddr ?? (listener && !udp);
    if reuse { setIntOpt(fd, SOL_SOCKET, SO_REUSEADDR, 1, "SO_REUSEADDR")?; }
    if o.reusePort {
        if SO_REUSEPORT < 0 { return NetError.Unsupported("SO_REUSEPORT on this system"); }
        setIntOpt(fd, SOL_SOCKET, SO_REUSEPORT, 1, "SO_REUSEPORT")?;
    }
    if o.recvBuffer > 0 { setIntOpt(fd, SOL_SOCKET, SO_RCVBUF, o.recvBuffer, "SO_RCVBUF")?; }
    if o.sendBuffer > 0 { setIntOpt(fd, SOL_SOCKET, SO_SNDBUF, o.sendBuffer, "SO_SNDBUF")?; }
    let v6 = o.v6Only;
    if family == AF_INET6 && v6 != null { setIntOpt(fd, IPPROTO_IPV6, IPV6_V6ONLY, v6 ? 1 : 0, "IPV6_V6ONLY")?; }
    if !o.device.isEmpty() { bindDevice(fd, family, o.device)?; }
    if o.ttl > 0 { setTtlOpt(fd, family, o.ttl)?; }
    if udp { return; }
    if o.keepAlive { setKeepAliveOn(fd, o.keepAliveParams)?; }
    let lg = o.linger;
    if lg != null { setLingerOpt(fd, lg)?; }
}

// applyAccepted gives an accepted stream the listener's stream options
// (the buffer sizes it inherits from the listening socket).
fn applyAccepted(i32 fd, view SockOptions o) : void ! NetError {
    if o.keepAlive { setKeepAliveOn(fd, o.keepAliveParams)?; }
    let lg = o.linger;
    if lg != null { setLingerOpt(fd, lg)?; }
}

impl Stream {
    fn noDelay(view self) : bool ! NetError unsafe { getIntOpt(boxFd(self.b), IPPROTO_TCP, TCP_NODELAY)? != 0 }
    fn keepAlive(view self) : bool ! NetError unsafe { getIntOpt(boxFd(self.b), SOL_SOCKET, SO_KEEPALIVE)? != 0 }

    // setKeepAliveParams turns keep-alive on with the given probe timing.
    fn setKeepAliveParams(view self, KeepAlive k) : void ! NetError unsafe { setKeepAliveOn(boxFd(self.b), k) }

    // keepAliveParams reads the probe timing back (in whole seconds).
    fn keepAliveParams(view self) : KeepAlive ! NetError unsafe {
        let fd = boxFd(self.b);
        KeepAlive {
            idle: Duration { nanos: getIntOpt(fd, IPPROTO_TCP, TCP_KEEPIDLE)? * 1000000000 },
            interval: Duration { nanos: getIntOpt(fd, IPPROTO_TCP, TCP_KEEPINTVL)? * 1000000000 },
            count: getIntOpt(fd, IPPROTO_TCP, TCP_KEEPCNT)?,
        }
    }

    // setLinger makes close wait up to d for queued data to go out (null,
    // the default: close returns at once and the system sends it); 0.s
    // makes close reset the connection.
    fn setLinger(view self, Duration? d) : void ! NetError unsafe { setLingerOpt(boxFd(self.b), d) }
    fn linger(view self) : Duration? ! NetError unsafe { getLingerOpt(boxFd(self.b)) }

    // The kernel's buffer sizes. Linux reports twice what was set (it
    // counts its bookkeeping too).
    fn setRecvBufferSize(view self, int n) : void ! NetError unsafe { setIntOpt(boxFd(self.b), SOL_SOCKET, SO_RCVBUF, n, "SO_RCVBUF") }
    fn recvBufferSize(view self) : int ! NetError unsafe { getIntOpt(boxFd(self.b), SOL_SOCKET, SO_RCVBUF) }
    fn setSendBufferSize(view self, int n) : void ! NetError unsafe { setIntOpt(boxFd(self.b), SOL_SOCKET, SO_SNDBUF, n, "SO_SNDBUF") }
    fn sendBufferSize(view self) : int ! NetError unsafe { getIntOpt(boxFd(self.b), SOL_SOCKET, SO_SNDBUF) }

    fn setTtl(view self, int ttl) : void ! NetError unsafe { setTtlOpt(boxFd(self.b), self.b[0].family, ttl) }
    fn ttl(view self) : int ! NetError unsafe { getTtlOpt(boxFd(self.b), self.b[0].family) }

    // setRawOption and rawOption set and read an int option by its
    // system numbers, for options this module has no method for.
    fn setRawOption(view self, int level, int name, int value) : void ! NetError unsafe {
        setIntOpt(boxFd(self.b), i32.wrap(level), i32.wrap(name), value, "{level}/{name}")
    }
    fn rawOption(view self, int level, int name) : int ! NetError unsafe { getIntOpt(boxFd(self.b), i32.wrap(level), i32.wrap(name)) }
}

impl Listener {
    fn setRecvBufferSize(view self, int n) : void ! NetError unsafe { setIntOpt(boxFd(self.b), SOL_SOCKET, SO_RCVBUF, n, "SO_RCVBUF") }
    fn recvBufferSize(view self) : int ! NetError unsafe { getIntOpt(boxFd(self.b), SOL_SOCKET, SO_RCVBUF) }
    fn setSendBufferSize(view self, int n) : void ! NetError unsafe { setIntOpt(boxFd(self.b), SOL_SOCKET, SO_SNDBUF, n, "SO_SNDBUF") }
    fn sendBufferSize(view self) : int ! NetError unsafe { getIntOpt(boxFd(self.b), SOL_SOCKET, SO_SNDBUF) }
    fn reuseAddr(view self) : bool ! NetError unsafe { getIntOpt(boxFd(self.b), SOL_SOCKET, SO_REUSEADDR)? != 0 }

    fn reusePort(view self) : bool ! NetError unsafe {
        if SO_REUSEPORT < 0 { return false; }
        getIntOpt(boxFd(self.b), SOL_SOCKET, SO_REUSEPORT)? != 0
    }

    // v6Only reports whether an IPv6 listener takes IPv6 only (false for
    // IPv4 listeners).
    fn v6Only(view self) : bool ! NetError unsafe {
        if self.b[0].family != AF_INET6 { return false; }
        getIntOpt(boxFd(self.b), IPPROTO_IPV6, IPV6_V6ONLY)? != 0
    }

    fn setRawOption(view self, int level, int name, int value) : void ! NetError unsafe {
        setIntOpt(boxFd(self.b), i32.wrap(level), i32.wrap(name), value, "{level}/{name}")
    }
    fn rawOption(view self, int level, int name) : int ! NetError unsafe { getIntOpt(boxFd(self.b), i32.wrap(level), i32.wrap(name)) }
}

impl UdpSocket {
    fn setRecvBufferSize(view self, int n) : void ! NetError unsafe { setIntOpt(boxFd(self.b), SOL_SOCKET, SO_RCVBUF, n, "SO_RCVBUF") }
    fn recvBufferSize(view self) : int ! NetError unsafe { getIntOpt(boxFd(self.b), SOL_SOCKET, SO_RCVBUF) }
    fn setSendBufferSize(view self, int n) : void ! NetError unsafe { setIntOpt(boxFd(self.b), SOL_SOCKET, SO_SNDBUF, n, "SO_SNDBUF") }
    fn sendBufferSize(view self) : int ! NetError unsafe { getIntOpt(boxFd(self.b), SOL_SOCKET, SO_SNDBUF) }
    fn broadcast(view self) : bool ! NetError unsafe { getIntOpt(boxFd(self.b), SOL_SOCKET, SO_BROADCAST)? != 0 }
    fn setTtl(view self, int ttl) : void ! NetError unsafe { setTtlOpt(boxFd(self.b), self.b[0].family, ttl) }
    fn ttl(view self) : int ! NetError unsafe { getTtlOpt(boxFd(self.b), self.b[0].family) }

    // bindDevice limits the socket to one network interface.
    fn bindDevice(view self, str name) : void ! NetError unsafe { bindDevice(boxFd(self.b), self.b[0].family, name) }

    fn setRawOption(view self, int level, int name, int value) : void ! NetError unsafe {
        setIntOpt(boxFd(self.b), i32.wrap(level), i32.wrap(name), value, "{level}/{name}")
    }
    fn rawOption(view self, int level, int name) : int ! NetError unsafe { getIntOpt(boxFd(self.b), i32.wrap(level), i32.wrap(name)) }
}
