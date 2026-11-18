// net: TCP and UDP messaging.
//
//   let server = net.listen(":7777")?;                       // TCP
//   let server = net.listen(":7777", { proto: .udp })?;       // UDP
//   let conn = await net.connect("host:7777")?;
//   await conn.send(state)?;
//   for await msg in server.messages<PlayerState>() { ... }
//
// Packed structs travel as their exact bytes; other types use the
// generated binary encoding (core.encode). TCP messages are framed with a
// 4-byte little-endian length; a UDP message is one datagram.

import http;

@cname("socket") extern c fn c_socket(i32 domain, i32 kind, i32 proto) : i32;
@cname("bind") extern c fn c_bind(i32 fd, *u8 addr, u32 len) : i32;
@cname("listen") extern c fn c_listen(i32 fd, i32 backlog) : i32;
@cname("accept") extern c fn c_accept(i32 fd, *u8 addr, *u32 len) : i32;
@cname("connect") extern c fn c_connect(i32 fd, *u8 addr, u32 len) : i32;
@cname("send") extern c fn c_send(i32 fd, *u8 buf, int n, i32 flags) : int;
@cname("recv") extern c fn c_recv(i32 fd, *u8 buf, int n, i32 flags) : int;
@cname("sendto") extern c fn c_sendto(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, u32 len) : int;
@cname("recvfrom") extern c fn c_recvfrom(i32 fd, *u8 buf, int n, i32 flags, *u8 addr, *u32 len) : int;
@cname("close") extern c fn c_close(i32 fd) : i32;
@cname("setsockopt") extern c fn c_setsockopt(i32 fd, i32 level, i32 name, *u8 val, u32 len) : i32;
@cname("getaddrinfo") extern c fn c_getaddrinfo(*u8 host, *u8 port, *u8 hints, *u8 res) : i32;
@cname("freeaddrinfo") extern c fn c_freeaddrinfo(*u8 res);
@cname("poll") extern c fn c_poll(*u8 fds, u64 n, i32 timeout) : i32;
@cname("getsockname") extern c fn c_getsockname(i32 fd, *u8 addr, *u32 len) : i32;

enum Proto { tcp, udp }
enum Compress { none, lz4 }
enum Codec { binary, json }

// Options for listen and connect. Every field has a default.
struct ListenOptions {
    Proto    proto      = .tcp;
    bool     reliable   = false;   // reserved: ordered/acked UDP is not implemented yet
    int      tickRate   = 0;
    int      maxClients = 64;
    Compress compress   = .none;   // reserved: lz4 is not implemented yet
    Codec    codec      = .binary;
    int      timeoutMs  = 5000;
}

enum NetError {
    BadAddress(str addr),
    Refused(str addr),
    Timeout,
    Closed,
    Cancelled,
    TooLarge,
    Decode,
    Io(str message),
    Unsupported(str what),
}

// ---------------------------------------------------------------- addresses

struct Addr {
    [128]u8 bytes;
    u32 len;
    i32 family;
    i32 kind;
    i32 proto;
}

fn resolve(str addr, bool udp, bool passive) : Addr ! NetError -> unsafe {
    let colon = addr.rfind(":");
    if colon == null { return NetError.BadAddress(addr); }
    var host = addr.sub(0, colon);
    let port = addr.sub(colon + 1, addr.len);
    if host.startsWith("[") && host.endsWith("]") { host = host.sub(1, host.len - 1); }
    var [6]int hints;
    let hp = mem.cast<i32>(mem.addr(hints));
    hp[0] = passive ? 1 : 0;      // ai_flags: AI_PASSIVE
    hp[1] = 0;                    // ai_family: AF_UNSPEC
    hp[2] = udp ? 2 : 1;          // ai_socktype
    var *u8 res = mem.null<u8>();
    let hostp = host.isEmpty() ? mem.null<u8>() : host.cstr();
    if c_getaddrinfo(hostp, port.cstr(), mem.cast<u8>(mem.addr(hints)), mem.cast<u8>(mem.addr(res))) != 0 || mem.isNull(res) {
        return NetError.BadAddress(addr);
    }
    let ai = mem.cast<i32>(res);
    var a = emptyAddr();
    a.len = u32.wrap(ai[4]);
    a.family = ai[1];
    a.kind = ai[2];
    a.proto = ai[3];
    let sa = mem.cast<*u8>(mem.offset(res, 24))[0];
    core.memcpy(mem.cast<u8>(mem.addr(a.bytes)), sa, int(a.len));
    c_freeaddrinfo(res);
    a
}

fn emptyAddr() : Addr -> { var Addr a; a }

fn addrString(view Addr a) : str -> unsafe {
    let b = mem.cast<u8>(mem.addr(a.bytes));
    if a.family == 2 {
        let port = (int(b[2]) << 8) | int(b[3]);
        return "{b[4]}.{b[5]}.{b[6]}.{b[7]}:{port}";
    }
    "ipv6"
}

fn waitReadable(i32 fd, int timeoutMs) : bool ! NetError -> unsafe {
    var [1]int pfd;
    let p = mem.cast<i32>(mem.addr(pfd));
    p[0] = fd;
    p[1] = 1; // POLLIN in the low short of the second int
    var waited = 0;
    loop {
        if core.taskCancelled() { return NetError.Cancelled; }
        let r = c_poll(mem.cast<u8>(mem.addr(pfd)), 1, 50);
        if r > 0 { return true; }
        if r < 0 { return NetError.Io("poll failed"); }
        waited += 50;
        if timeoutMs >= 0 && waited >= timeoutMs { return false; }
    }
}

fn sendAll(i32 fd, *u8 p, int n) : void ! NetError -> unsafe {
    var off = 0;
    while off < n {
        let w = c_send(fd, mem.offset(p, off), n - off, 16384); // MSG_NOSIGNAL
        if w <= 0 { return NetError.Closed; }
        off += w;
    }
}

fn recvAll(i32 fd, *u8 p, int n) : void ! NetError -> unsafe {
    var off = 0;
    while off < n {
        if !waitReadable(fd, -1)? { return NetError.Timeout; }
        let r = c_recv(fd, mem.offset(p, off), n - off, 0);
        if r <= 0 { return NetError.Closed; }
        off += r;
    }
}

fn encodeMsg<T>(view T msg) : StrBuf -> {
    var b = StrBuf.new();
    core.encode(msg, ref b);
    b
}

fn sendFrame<T>(i32 fd, view T msg) : void ! NetError -> unsafe {
    var body = encodeMsg(msg);
    var [1]u32 hdr;
    hdr[0] = u32.wrap(body.len);
    sendAll(fd, mem.cast<u8>(mem.addr(hdr)), 4)?;
    sendAll(fd, body.rawData(), body.len)?;
}

fn recvFrame<T>(i32 fd) : T ! NetError -> unsafe {
    var [1]u32 hdr;
    recvAll(fd, mem.cast<u8>(mem.addr(hdr)), 4)?;
    let n = int(hdr[0]);
    if n > 64 * 1024 * 1024 { return NetError.TooLarge; }
    let buf = core.malloc(n + 1);
    defer core.free(buf);
    recvAll(fd, buf, n)?;
    var pos = 0;
    match core.decode<T>(buf, n, ref pos) {
        Ok(v) => v,
        Err(e) => NetError.Decode,
    }
}

// ---------------------------------------------------------------- Conn

// Conn is a connection to a peer (a TCP stream or a connected UDP socket).
struct Conn {
    priv i32 fd;
    priv bool udp;
    priv int timeoutMs;
}

impl Conn {
    async fn send<T>(view self, view T msg) : void ! NetError -> unsafe {
        if self.udp {
            var body = encodeMsg(msg);
            if c_send(self.fd, body.rawData(), body.len, 16384) < 0 { return NetError.Closed; }
            return;
        }
        sendFrame(self.fd, msg)
    };

    async fn recv<T>(view self) : T ! NetError -> unsafe {
        if self.udp {
            if !waitReadable(self.fd, self.timeoutMs)? { return NetError.Timeout; }
            var [65536]u8 buf;
            let n = c_recv(self.fd, mem.cast<u8>(mem.addr(buf)), 65536, 0);
            if n < 0 { return NetError.Closed; }
            var pos = 0;
            return match core.decode<T>(mem.cast<u8>(mem.addr(buf)), n, ref pos) {
                Ok(v) => v,
                Err(e) => NetError.Decode,
            };
        }
        recvFrame<T>(self.fd)
    };

    // request sends a str request and waits for one reply of type T.
    async fn request<T>(view self, str req) : T ! NetError -> {
        await self.send(req)?;
        await self.recv<T>()
    }

    fn close(ref self) -> unsafe {
        if self.fd >= 0 {
            c_close(self.fd);
            self.fd = -1;
        }
    }

    fn rawFd(view self) : i32 -> self.fd;
}

// connect opens a connection to "host:port".
async fn connect(str addr, ListenOptions opts = {}) : Conn ! NetError -> unsafe {
    let udp = opts.proto == Proto.udp;
    let a = resolve(addr, udp, false)?;
    let fd = c_socket(a.family, a.kind, a.proto);
    if fd < 0 { return NetError.Io("socket failed"); }
    if c_connect(fd, mem.cast<u8>(mem.addr(a.bytes)), a.len) != 0 {
        c_close(fd);
        return NetError.Refused(addr);
    }
    Conn { fd: fd, udp: udp, timeoutMs: opts.timeoutMs }
}

// ---------------------------------------------------------------- Server

struct Peer {
    Addr addr;
    i32 fd;     // TCP client socket, -1 for UDP peers
}

// Server accepts TCP clients or receives UDP datagrams.
struct Server {
    priv i32 fd;
    priv bool udp;
    priv ListenOptions opts;
    priv List<Peer> peers;
}

// listen starts a server on "host:port" (":7777" for all interfaces).
fn listen(str addr, ListenOptions opts = {}) : Server ! NetError -> unsafe {
    let udp = opts.proto == Proto.udp;
    let a = resolve(addr, udp, true)?;
    let fd = c_socket(a.family, a.kind, a.proto);
    if fd < 0 { return NetError.Io("socket failed"); }
    var i32 one = 1;
    c_setsockopt(fd, 1, 2, mem.cast<u8>(mem.addr(one)), 4);
    if c_bind(fd, mem.cast<u8>(mem.addr(a.bytes)), a.len) != 0 {
        c_close(fd);
        return NetError.Io("cannot bind {addr}");
    }
    if !udp && c_listen(fd, 128) != 0 {
        c_close(fd);
        return NetError.Io("cannot listen on {addr}");
    }
    Server { fd: fd, udp: udp, opts: opts, peers: List<Peer>() }
}

impl Server {
    // port is the bound port (useful with ":0").
    fn port(view self) : int -> unsafe {
        var a = emptyAddr();
        a.len = 128;
        c_getsockname(self.fd, mem.cast<u8>(mem.addr(a.bytes)), mem.addr(a.len));
        let b = mem.cast<u8>(mem.addr(a.bytes));
        (int(b[2]) << 8) | int(b[3])
    };

    // accept waits for the next TCP client.
    fn accept(ref self) : Conn ! NetError -> unsafe {
        if self.udp { return NetError.Unsupported("accept on a UDP server"); }
        if !waitReadable(self.fd, -1)? { return NetError.Timeout; }
        let c = c_accept(self.fd, mem.null<u8>(), mem.null<u32>());
        if c < 0 { return NetError.Io("accept failed"); }
        Conn { fd: c, udp: false, timeoutMs: self.opts.timeoutMs }
    };

    // messages iterates incoming messages of type T until the task is
    // cancelled or the server closes.
    fn messages<T>(view self) : Messages<T> -> unsafe { Messages<T> { server: mem.addr(self) } };

    // receive waits for one message (and remembers its sender for broadcast).
    fn receive<T>(ref self) : T ! NetError -> unsafe {
        loop {
            if self.udp {
                if !waitReadable(self.fd, -1)? { continue; }
                var [65536]u8 buf;
                var from = emptyAddr();
                from.len = 128;
                from.family = 2;
                let n = c_recvfrom(self.fd, mem.cast<u8>(mem.addr(buf)), 65536, 0, mem.cast<u8>(mem.addr(from.bytes)), mem.addr(from.len));
                if n < 0 { return NetError.Closed; }
                ref self.remember(from, -1);
                var pos = 0;
                match core.decode<T>(mem.cast<u8>(mem.addr(buf)), n, ref pos) {
                    Ok(v) => { return v; },
                    Err(e) => { continue; },
                }
            }
            // TCP: poll the listener and every client
            let count = self.peers.len + 1;
            let fds = mem.cast<i32>(core.calloc(count, 8));
            defer core.free(mem.cast<u8>(fds));
            fds[0] = self.fd;
            fds[1] = 1;
            var i = 0;
            while i < self.peers.len {
                fds[(i + 1) * 2] = self.peers[i].fd;
                fds[(i + 1) * 2 + 1] = 1;
                i += 1;
            }
            if core.taskCancelled() { return NetError.Cancelled; }
            let r = c_poll(mem.cast<u8>(fds), u64(count), 50);
            if r <= 0 { continue; }
            if (fds[1] >> 16) != 0 {
                let c = c_accept(self.fd, mem.null<u8>(), mem.null<u32>());
                if c >= 0 && self.peers.len < self.opts.maxClients {
                    ref self.peers.push(Peer { addr: emptyAddr(), fd: c });
                }
            }
            var k = 0;
            while k < count - 1 {
                if (fds[(k + 1) * 2 + 1] >> 16) != 0 {
                    let fd = fds[(k + 1) * 2];
                    match recvFrame<T>(fd) {
                        Ok(v) => { return v; },
                        Err(e) => {
                            c_close(fd);
                            ref self.dropPeer(fd);
                            break;
                        },
                    }
                }
                k += 1;
            }
        }
    };

    priv fn remember(ref self, view Addr a, i32 fd) -> unsafe {
        for p in self.peers {
            if p.addr.len == a.len && core.memcmp(mem.cast<u8>(mem.addr(p.addr.bytes)), mem.cast<u8>(mem.addr(a.bytes)), int(a.len)) == 0 {
                return;
            }
        }
        if self.peers.len < self.opts.maxClients {
            ref self.peers.push(Peer { addr: a, fd: fd });
        }
    };

    priv fn dropPeer(ref self, i32 fd) -> {
        var i = 0;
        while i < self.peers.len {
            if self.peers[i].fd == fd {
                ref self.peers.swapRemove(i);
                return;
            }
            i += 1;
        }
    }

    // broadcast sends msg to every known client.
    fn broadcast<T>(view self, view T msg) : void ! NetError -> unsafe {
        if self.udp {
            var body = encodeMsg(msg);
            for p in self.peers {
                c_sendto(self.fd, body.rawData(), body.len, 16384, mem.cast<u8>(mem.addr(p.addr.bytes)), p.addr.len);
            }
            return;
        }
        for p in self.peers {
            let ignored = sendFrame(p.fd, msg);
        }
    };

    fn clientCount(view self) : int -> self.peers.len;

    fn close(ref self) -> unsafe {
        for p in self.peers {
            if p.fd >= 0 { c_close(p.fd); }
        }
        ref self.peers.clear();
        if self.fd >= 0 {
            c_close(self.fd);
            self.fd = -1;
        }
    };
}


// Messages<T> yields decoded messages; see Server.messages.
struct Messages<T> {
    priv *Server server;
}

impl<T> Messages<T> {
    fn next(ref self) : T? -> unsafe {
        match ref self.server[0].receive<T>() {
            Ok(v) => v,
            Err(e) => null,
        }
    };
}
