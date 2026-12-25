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

import std.net.http;
import std.net.tls;
import std.io.compression.lz4;

// The socket calls (c_socket ... c_getsockname), the numbers that differ
// between systems (SOL_SOCKET, SO_REUSEADDR, MSG_NOSIGNAL, AI_ADDR_OFF), the
// pollfd layout (pollSet, pollReady, POLLFD_SIZE) and sockInit are per OS:
// net_unix.bi, net_linux.bi, net_darwin.bi and net_windows.bi.

enum Proto { tcp, udp }
enum Compress { none, lz4 }
enum Codec { binary, json }

// Options for listen and connect. Every field has a default.
struct ListenOptions {
    Proto    proto      = .tcp;
    bool     reliable   = false;   // UDP: acked, retransmitted, in order (see "reliable UDP")
    int      tickRate   = 0;       // reserved: accepted, not used yet
    int      maxClients = 64;
    Compress compress   = .none;   // .lz4: message bodies as LZ4 blocks (both sides must agree)
    Codec    codec      = .binary; // reserved: messages always use the binary encoding so far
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
    NotFound(str host),
    Tls(str message),
}

// ---------------------------------------------------------------- addresses

struct Addr {
    [128]u8 bytes;
    u32 len;
    i32 family;
    i32 kind;
    i32 proto;
}

fn resolve(str addr, bool udp, bool passive) : Addr ! NetError unsafe {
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
    let sa = mem.cast<*u8>(mem.offset(res, AI_ADDR_OFF))[0];
    core.memcpy(mem.cast<u8>(mem.addr(a.bytes)), sa, int(a.len));
    c_freeaddrinfo(res);
    a
}

fn emptyAddr() : Addr { var Addr a; a }

// addrString is "1.2.3.4:80" or "[2001:db8::1]:80".
fn addrString(view Addr a) : str {
    if a.family == AF_INET6 { return "[{a.ip()}]:{a.port()}"; }
    if a.family == AF_INET { return "{a.ip()}:{a.port()}"; }
    "?"
}

fn waitReadable(i32 fd, int timeoutMs) : bool ! NetError unsafe {
    if core.inTask() {
        let r = core.waitIo(int(fd), false, timeoutMs >= 0 ? core.nowNanos() + timeoutMs * 1000000 : 0);
        if r == core.WAKE_OK { return true; }
        if r == core.WAKE_TIMEOUT { return false; }
        if r == core.WAKE_CANCEL { return NetError.Cancelled; }
        if r == core.WAKE_CLOSED { return NetError.Closed; }
    }
    var [2]int pfd;
    pollSet(mem.cast<u8>(mem.addr(pfd)), 0, fd);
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

fn sendAll(i32 fd, *u8 p, int n) : void ! NetError unsafe {
    var off = 0;
    while off < n {
        let w = c_send(fd, mem.offset(p, off), n - off, MSG_NOSIGNAL);
        if w <= 0 { return NetError.Closed; }
        off += w;
    }
}

fn recvAll(i32 fd, *u8 p, int n) : void ! NetError unsafe {
    var off = 0;
    while off < n {
        if !waitReadable(fd, -1)? { return NetError.Timeout; }
        let r = c_recv(fd, mem.offset(p, off), n - off, 0);
        if r <= 0 { return NetError.Closed; }
        off += r;
    }
}

fn encodeMsg<T>(view T msg) : StrBuf {
    var b = StrBuf.new();
    core.encode(msg, ref b);
    b
}

// packBody is a message's encoded body as it travels: as it is, or with
// compress: .lz4, its length (u32) and an LZ4 block.
fn packBody(StrBuf body, bool useLz4) : StrBuf unsafe {
    if !useLz4 { return body; }
    let block = lz4.compressRaw(body.rawData(), body.len);
    var out = StrBuf.withCapacity(block.len + 4);
    var [1]u32 n;
    n[0] = u32.wrap(body.len);
    ref out.writeBytes(mem.cast<u8>(mem.addr(n)), 4);
    ref out.writeBytes(mem.cast<u8>(block.asSlice().data()), block.len);
    out
}

fn encodePacked<T>(view T msg, bool useLz4) : StrBuf { packBody(encodeMsg(msg), useLz4) }

// decodeBody decodes a message from n bytes at p (packed as packBody packs).
fn decodeBody<T>(*u8 p, int n, bool useLz4) : T ! NetError unsafe {
    var pos = 0;
    if !useLz4 {
        return match core.decode<T>(p, n, ref pos) {
            Ok(v) => v,
            Err(e) => NetError.Decode,
        };
    }
    if n < 4 { return NetError.Decode; }
    let size = int(mem.cast<u32>(p)[0]);
    if size > 64 * 1024 * 1024 { return NetError.TooLarge; }
    let raw = match lz4.decompressRaw(mem.offset(p, 4), n - 4, size) {
        Ok(r) => r,
        Err(e) => { return NetError.Decode; },
    };
    match core.decode<T>(mem.cast<u8>(raw.asSlice().data()), raw.len, ref pos) {
        Ok(v) => v,
        Err(e) => NetError.Decode,
    }
}

fn sendFrame<T>(i32 fd, view T msg, bool useLz4 = false) : void ! NetError unsafe {
    var body = encodePacked(msg, useLz4);
    var [1]u32 hdr;
    hdr[0] = u32.wrap(body.len);
    sendAll(fd, mem.cast<u8>(mem.addr(hdr)), 4)?;
    sendAll(fd, body.rawData(), body.len)?;
}

fn recvFrame<T>(i32 fd, bool useLz4 = false) : T ! NetError unsafe {
    var [1]u32 hdr;
    recvAll(fd, mem.cast<u8>(mem.addr(hdr)), 4)?;
    let n = int(hdr[0]);
    if n > 64 * 1024 * 1024 { return NetError.TooLarge; }
    let buf = core.malloc(n + 1);
    defer core.free(buf);
    recvAll(fd, buf, n)?;
    decodeBody<T>(buf, n, useLz4)
}

// ---------------------------------------------------------------- reliable UDP
//
// With { proto: .udp, reliable: true } every message datagram carries a
// kind byte and a sequence number: [1][u32 seq][body]; the receiver answers
// [2][u32 seq]. A sender waits for each message's ack, sending it again
// with a growing interval (25 ms, growing by half up to 250 ms) until
// timeoutMs, so
// messages arrive once and in order. A receiver delivers sequence numbers
// at or after the next one it expects and drops older ones (duplicates of
// messages it already has).

const REL_DATA = 1;
const REL_ACK = 2;
const REL_HDR = 5;

// RelPeer is one side's sequence state for a peer.
struct RelPeer {
    Addr addr;
    u32 sendSeq;
    u32 recvSeq;
    bool recvKnown;
}

// Inbound is a message that arrived while a sender waited for acks.
struct Inbound {
    Addr from;
    str body;
}

struct RelState {
    List<RelPeer> peers;
    List<Inbound> inbox;
}

fn relNew() : *RelState unsafe {
    let st = mem.alloc<RelState>(1);
    mem.write(st, 0, RelState { peers: List<RelPeer>(), inbox: List<Inbound>() });
    st
}

fn relFree(*RelState st) unsafe {
    mem.drop(st, 0);
    mem.free(st);
}

fn sameAddr(view Addr a, view Addr b) : bool unsafe {
    a.len == b.len && core.memcmp(mem.cast<u8>(mem.addr(a.bytes)), mem.cast<u8>(mem.addr(b.bytes)), int(a.len)) == 0
}

// relPeer finds (or adds) the state for a peer, with a random first
// sequence number so a restarted peer is not mistaken for duplicates.
fn relPeer(*RelState st, view Addr a) : int unsafe {
    var i = 0;
    while i < st[0].peers.len {
        if sameAddr(st[0].peers[i].addr, a) { return i; }
        i += 1;
    }
    let seed = u32.wrap(core.nowNanos() ^ (core.nowNanos() >> 29));
    ref st[0].peers.push(RelPeer { addr: a, sendSeq: seed * 2654435761, recvSeq: 0, recvKnown: false });
    st[0].peers.len - 1
}

// seqAtOrAfter compares sequence numbers that wrap around.
fn seqAtOrAfter(u32 a, u32 b) : bool { i32.wrap(int(a - b)) >= 0 }

fn relPacket(int kind, u32 seq, *u8 body, int n) : StrBuf unsafe {
    var b = StrBuf.withCapacity(n + REL_HDR);
    ref b.writeByte(u8.wrap(kind));
    var [1]u32 s;
    s[0] = seq;
    ref b.writeBytes(mem.cast<u8>(mem.addr(s)), 4);
    ref b.writeBytes(body, n);
    b
}

fn sendDatagram(i32 fd, view StrBuf pkt, view Addr to, bool connected) unsafe {
    if connected {
        c_send(fd, pkt.rawData(), pkt.len, MSG_NOSIGNAL);
    } else {
        c_sendto(fd, pkt.rawData(), pkt.len, MSG_NOSIGNAL, mem.cast<u8>(mem.addr(to.bytes)), to.len);
    }
}

// relIncoming handles a datagram from a peer: data is acked, and queued
// when it is new; an ack is returned as its sequence number.
fn relIncoming(*RelState st, i32 fd, *u8 p, int n, view Addr from, bool connected) : u32? unsafe {
    if n < REL_HDR { return null; }
    let kind = int(p[0]);
    let seq = mem.cast<u32>(mem.offset(p, 1))[0];
    if kind == REL_ACK { return seq; }
    if kind != REL_DATA { return null; }
    var empty = StrBuf.new();
    let ack = relPacket(REL_ACK, seq, empty.rawData(), 0);
    sendDatagram(fd, ack, from, connected);
    let i = relPeer(st, from);
    if st[0].peers[i].recvKnown && !seqAtOrAfter(seq, st[0].peers[i].recvSeq) { return null; }
    st[0].peers[i].recvSeq = seq + 1;
    st[0].peers[i].recvKnown = true;
    ref st[0].inbox.push(Inbound { from: from, body: core.strFromBytes(mem.offset(p, REL_HDR), n - REL_HDR) });
    null
}

struct Pending {
    Addr to;
    u32 seq;
    StrBuf pkt;
    bool acked;
}

// relSendAll sends one message to each peer in tos and waits until every
// one has acked it or timeoutMs passes (NetError.Timeout when connected,
// that is from a Conn; a server gives up on peers that stay silent).
fn relSendAll(*RelState st, i32 fd, view List<Addr> tos, view StrBuf body, int timeoutMs, bool connected) : void ! NetError unsafe {
    var pend = List<Pending>();
    for a in tos {
        let i = relPeer(st, a);
        let seq = st[0].peers[i].sendSeq;
        st[0].peers[i].sendSeq = seq + 1;
        ref pend.push(Pending { to: a, seq: seq, pkt: relPacket(REL_DATA, seq, body.rawData(), body.len), acked: false });
    }
    let deadline = core.nowNanos() + (timeoutMs > 0 ? timeoutMs : 5000) * 1000000;
    var rto = 25000000;
    let bp = core.malloc(DGRAM_MAX);
    defer core.free(bp);
    loop {
        var left = 0;
        for p in pend {
            if !p.acked {
                sendDatagram(fd, p.pkt, p.to, connected);
                left += 1;
            }
        }
        if left == 0 { return; }
        let until = min(core.nowNanos() + rto, deadline);
        loop {
            let wait = until - core.nowNanos();
            if wait <= 0 { break; }
            match waitFd(fd, false, wait) {
                Ok(v) => {},
                Err(e) => match e {
                    Timeout => { break; },
                    _ => { return e; },
                },
            }
            var raw = emptyAddr();
            raw.len = 128;
            let n = connected ? c_recv(fd, bp, 65536, 0) : c_recvfrom(fd, bp, 65536, 0, mem.cast<u8>(mem.addr(raw.bytes)), mem.addr(raw.len));
            if n < 0 { continue; }
            let from = connected ? tos[0] : addrFromRaw(mem.cast<u8>(mem.addr(raw.bytes)), int(raw.len), true, false);
            let acked = relIncoming(st, fd, bp, n, from, connected);
            if acked != null {
                var all = true;
                var k = 0;
                while k < pend.len {
                    if !pend[k].acked && pend[k].seq == acked && sameAddr(pend[k].to, from) { pend[k].acked = true; }
                    if !pend[k].acked { all = false; }
                    k += 1;
                }
                if all { return; }
            }
        }
        if core.nowNanos() >= deadline {
            if connected { return NetError.Timeout; }
            return;
        }
        rto = min(rto * 3 / 2, 250000000);
    }
}

// ---------------------------------------------------------------- Conn

// Conn is a connection to a peer (a TCP stream or a connected UDP socket).
struct Conn {
    priv i32 fd;
    priv bool udp;
    priv int timeoutMs;
    priv bool lz4;
    priv *RelState rel;     // reliable UDP, else null
}

impl Conn {
    async fn send<T>(view self, view T msg) : void ! NetError unsafe {
        if self.udp {
            var body = encodePacked(msg, self.lz4);
            if !mem.isNull(self.rel) {
                var tos = List<Addr>();
                ref tos.push(emptyAddr());
                return relSendAll(self.rel, self.fd, tos, body, self.timeoutMs, true);
            }
            if c_send(self.fd, body.rawData(), body.len, MSG_NOSIGNAL) < 0 { return NetError.Closed; }
            return;
        }
        sendFrame(self.fd, msg, self.lz4)
    }

    async fn recv<T>(view self) : T ! NetError unsafe {
        if !self.udp { return recvFrame<T>(self.fd, self.lz4); }
        // not a zeroed 64 KiB array per call (#294)
        let bp = core.malloc(DGRAM_MAX);
        defer core.free(bp);
        loop {
            if !mem.isNull(self.rel) && self.rel[0].inbox.len > 0 {
                let m = ref self.rel[0].inbox.remove(0);
                return decodeBody<T>(m.body.cstr(), m.body.len, self.lz4);
            }
            if !waitReadable(self.fd, self.timeoutMs)? { return NetError.Timeout; }
            let n = c_recv(self.fd, bp, 65536, 0);
            if n < 0 { return NetError.Closed; }
            if mem.isNull(self.rel) { return decodeBody<T>(bp, n, self.lz4); }
            let ignored = relIncoming(self.rel, self.fd, bp, n, emptyAddr(), true);
        }
    }

    // request sends a str request and waits for one reply of type T.
    async fn request<T>(view self, str req) : T ! NetError {
        await self.send(req)?;
        await self.recv<T>()
    }

    fn close(ref self) unsafe {
        if self.fd >= 0 {
            c_close(self.fd);
            self.fd = -1;
        }
        if !mem.isNull(self.rel) {
            relFree(self.rel);
            self.rel = mem.null<RelState>();
        }
    }

    fn rawFd(view self) : i32 { self.fd }
}

fn connOf(i32 fd, bool udp, view ListenOptions opts) : Conn unsafe {
    let rel = udp && opts.reliable ? relNew() : mem.null<RelState>();
    Conn { fd: fd, udp: udp, timeoutMs: opts.timeoutMs, lz4: opts.compress == Compress.lz4, rel: rel }
}

// connect opens a connection to "host:port".
async fn connect(str addr, ListenOptions opts = {}) : Conn ! NetError unsafe {
    let udp = opts.proto == Proto.udp;
    let a = resolve(addr, udp, false)?;
    let fd = c_socket(a.family, a.kind, a.proto);
    sockInit(fd);
    if fd < 0 { return NetError.Io("socket failed"); }
    if c_connect(fd, mem.cast<u8>(mem.addr(a.bytes)), a.len) != 0 {
        c_close(fd);
        return NetError.Refused(addr);
    }
    connOf(fd, udp, opts)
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
    priv *RelState rel;     // reliable UDP, else null
}

// listen starts a server on "host:port" (":7777" for all interfaces).
fn listen(str addr, ListenOptions opts = {}) : Server ! NetError unsafe {
    let udp = opts.proto == Proto.udp;
    let a = resolve(addr, udp, true)?;
    let fd = c_socket(a.family, a.kind, a.proto);
    sockInit(fd);
    if fd < 0 { return NetError.Io("socket failed"); }
    var i32 one = 1;
    c_setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, mem.cast<u8>(mem.addr(one)), 4);
    if c_bind(fd, mem.cast<u8>(mem.addr(a.bytes)), a.len) != 0 {
        c_close(fd);
        return NetError.Io("cannot bind {addr}");
    }
    if !udp && c_listen(fd, 128) != 0 {
        c_close(fd);
        return NetError.Io("cannot listen on {addr}");
    }
    let rel = udp && opts.reliable ? relNew() : mem.null<RelState>();
    Server { fd: fd, udp: udp, opts: opts, peers: List<Peer>(), rel: rel }
}

impl Server {
    // port is the bound port (useful with ":0").
    fn port(view self) : int unsafe {
        var a = emptyAddr();
        a.len = 128;
        c_getsockname(self.fd, mem.cast<u8>(mem.addr(a.bytes)), mem.addr(a.len));
        let b = mem.cast<u8>(mem.addr(a.bytes));
        (int(b[2]) << 8) | int(b[3])
    }

    // accept waits for the next TCP client.
    fn accept(ref self) : Conn ! NetError unsafe {
        if self.udp { return NetError.Unsupported("accept on a UDP server"); }
        if !waitReadable(self.fd, -1)? { return NetError.Timeout; }
        let c = c_accept(self.fd, mem.null<u8>(), mem.null<u32>());
        if c < 0 { return NetError.Io("accept failed"); }
        sockInit(c);
        connOf(c, false, self.opts)
    }

    // messages iterates incoming messages of type T until the task is
    // cancelled or the server closes.
    fn messages<T>(view self) : Messages<T> unsafe { Messages<T> { server: mem.addr(self) } }

    // receive waits for one message (and remembers its sender for broadcast).
    fn receive<T>(ref self) : T ! NetError unsafe {
        let lz = self.opts.compress == Compress.lz4;
        loop {
            if self.udp {
                if !mem.isNull(self.rel) && self.rel[0].inbox.len > 0 {
                    let m = ref self.rel[0].inbox.remove(0);
                    ref self.remember(m.from, -1);
                    match decodeBody<T>(m.body.cstr(), m.body.len, lz) {
                        Ok(v) => { return v; },
                        Err(e) => { continue; },
                    }
                }
                if !waitReadable(self.fd, -1)? { continue; }
                let bp = core.malloc(DGRAM_MAX);
                defer core.free(bp);
                var raw = emptyAddr();
                raw.len = 128;
                let n = c_recvfrom(self.fd, bp, 65536, 0, mem.cast<u8>(mem.addr(raw.bytes)), mem.addr(raw.len));
                if n < 0 { return NetError.Closed; }
                let from = addrFromRaw(mem.cast<u8>(mem.addr(raw.bytes)), int(raw.len), true, false);
                if !mem.isNull(self.rel) {
                    let ignored = relIncoming(self.rel, self.fd, bp, n, from, false);
                    continue;
                }
                ref self.remember(from, -1);
                match decodeBody<T>(bp, n, lz) {
                    Ok(v) => { return v; },
                    Err(e) => { continue; },
                }
            }
            // TCP: poll the listener and every client
            let count = self.peers.len + 1;
            let fds = core.calloc(count, POLLFD_SIZE);
            defer core.free(fds);
            pollSet(fds, 0, self.fd);
            var i = 0;
            while i < self.peers.len {
                pollSet(fds, i + 1, self.peers[i].fd);
                i += 1;
            }
            if core.taskCancelled() { return NetError.Cancelled; }
            let r = c_poll(fds, u64(count), 50);
            if r <= 0 { continue; }
            if pollReady(fds, 0) {
                let c = c_accept(self.fd, mem.null<u8>(), mem.null<u32>());
                if c >= 0 { sockInit(c); }
                if c >= 0 && self.peers.len < self.opts.maxClients {
                    ref self.peers.push(Peer { addr: emptyAddr(), fd: c });
                }
            }
            var k = 0;
            while k < count - 1 {
                if pollReady(fds, k + 1) {
                    let fd = self.peers[k].fd;
                    match recvFrame<T>(fd, lz) {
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
    }

    priv fn remember(ref self, view Addr a, i32 fd) unsafe {
        for p in self.peers {
            if sameAddr(p.addr, a) { return; }
        }
        if self.peers.len < self.opts.maxClients {
            ref self.peers.push(Peer { addr: a, fd: fd });
        }
    }

    priv fn dropPeer(ref self, i32 fd) {
        var i = 0;
        while i < self.peers.len {
            if self.peers[i].fd == fd {
                ref self.peers.swapRemove(i);
                return;
            }
            i += 1;
        }
    }

    // broadcast sends msg to every known client. With reliable UDP it
    // returns once every client has acked it (or timeoutMs has passed).
    fn broadcast<T>(view self, view T msg) : void ! NetError unsafe {
        let lz = self.opts.compress == Compress.lz4;
        if self.udp {
            var body = encodePacked(msg, lz);
            if !mem.isNull(self.rel) {
                var tos = List<Addr>();
                for p in self.peers { ref tos.push(p.addr); }
                return relSendAll(self.rel, self.fd, tos, body, self.opts.timeoutMs, false);
            }
            for p in self.peers {
                c_sendto(self.fd, body.rawData(), body.len, MSG_NOSIGNAL, mem.cast<u8>(mem.addr(p.addr.bytes)), p.addr.len);
            }
            return;
        }
        for p in self.peers {
            let ignored = sendFrame(p.fd, msg, lz);
        }
    }

    fn clientCount(view self) : int { self.peers.len }

    fn close(ref self) unsafe {
        for p in self.peers {
            if p.fd >= 0 { c_close(p.fd); }
        }
        ref self.peers.clear();
        if self.fd >= 0 {
            c_close(self.fd);
            self.fd = -1;
        }
        if !mem.isNull(self.rel) {
            relFree(self.rel);
            self.rel = mem.null<RelState>();
        }
    }
}

// Messages<T> yields decoded messages; see Server.messages.
struct Messages<T> {
    priv *Server server;
}

impl<T> Messages<T> {
    fn next(ref self) : T? unsafe {
        match ref self.server[0].receive<T>() {
            Ok(v) => v,
            Err(e) => null,
        }
    }
}

// ================================================================ byte streams
//
// Stream is a TCP connection carrying raw bytes (optionally TLS, from
// net.tls), Listener accepts them, and UdpSocket sends and receives raw
// datagrams. Sockets are non-blocking underneath: every wait goes through
// poll in slices of at most 50 ms, so a wait gives up with
// NetError.Cancelled once its task is cancelled, and with NetError.Timeout
// after the stream's timeout.
//
//   let s = await net.tcpConnect("example.com:80")?;
//   await s.writeText("GET / HTTP/1.0\r\nHost: example.com\r\n\r\n")?;
//   let status = await s.readLine()?;
//
//   let l = net.tcpListen(":8080")?;
//   let c = await l.accept()?;

const AF_INET = 2;
const SOCK_STREAM = 1;
const SOCK_DGRAM = 2;
const IPPROTO_TCP = 6;
const IPPROTO_UDP = 17;
const IPPROTO_IPV6 = 41;
const TCP_NODELAY = 1;
// struct addrinfo's ai_next, the same on Linux, macOS and Windows
const AI_NEXT_OFF = 40;
const RBUF_SIZE = 16384;

impl Addr {
    // isV6 reports an IPv6 address.
    fn isV6(view self) : bool { self.family == AF_INET6 }

    // port is the port number (0 when none).
    fn port(view self) : int unsafe {
        let b = mem.cast<u8>(mem.addr(self.bytes));
        (int(b[2]) << 8) | int(b[3])
    }

    // ip is the address without its port: "127.0.0.1", "::1", "fe80::1%2".
    // isLoopback reports whether this is 127.0.0.0/8 or ::1.
    fn isLoopback(view self) : bool unsafe {
        let b = mem.cast<u8>(mem.addr(self.bytes));
        if self.family == AF_INET { return b[4] == 127; }
        if self.family != AF_INET6 { return false; }
        for i in 8..23 {
            if b[i] != 0 { return false; }
        }
        b[23] == 1
    }

    fn ip(view self) : str unsafe {
        let b = mem.cast<u8>(mem.addr(self.bytes));
        if self.family == AF_INET { return "{b[4]}.{b[5]}.{b[6]}.{b[7]}"; }
        if self.family == AF_INET6 {
            let s = ip6String(mem.offset(b, 8));
            let scope = mem.cast<u32>(mem.offset(b, 24))[0];
            if scope != 0 { return "{s}%{scope}"; }
            return s;
        }
        "?"
    }

    // str is "ip:port", with the IPv6 address in brackets.
    fn str(view self) : str { addrString(self) }

    fn format(view self, ref StrBuf b, str spec) { ref b.write(addrString(self)); }
}

// ip6String formats 16 address bytes as RFC 5952 text: lowercase hex, the
// longest run of two or more zero groups as "::", IPv4-mapped addresses
// as ::ffff:1.2.3.4.
fn ip6String(*u8 p) : str unsafe {
    var [8]int g;
    for i in 0..8 { g[i] = (int(p[2 * i]) << 8) | int(p[2 * i + 1]); }
    if g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0 && g[5] == 0xffff {
        return "::ffff:{p[12]}.{p[13]}.{p[14]}.{p[15]}";
    }
    var bestAt = -1;
    var bestLen = 1;
    var i = 0;
    while i < 8 {
        if g[i] != 0 {
            i += 1;
            continue;
        }
        var j = i;
        while j < 8 && g[j] == 0 { j += 1; }
        if j - i > bestLen {
            bestAt = i;
            bestLen = j - i;
        }
        i = j;
    }
    var b = StrBuf.new();
    var k = 0;
    while k < 8 {
        if k == bestAt {
            ref b.write("::");
            k += bestLen;
            continue;
        }
        if k > 0 && k != bestAt + bestLen { ref b.writeByte(58); }
        ref b.write("{g[k]:x}");
        k += 1;
    }
    ref b.take()
}

fn isMapped4(*u8 p) : bool unsafe {
    var i = 0;
    while i < 10 {
        if p[i] != 0 { return false; }
        i += 1;
    }
    p[10] == 255 && p[11] == 255
}

// addrFromRaw makes an Addr from a sockaddr the system filled in. With
// unmap, an IPv4-mapped IPv6 address (a dual-stack socket's IPv4 peer)
// becomes the plain IPv4 address.
fn addrFromRaw(*u8 sa, int len, bool udp, bool unmap) : Addr unsafe {
    var a = emptyAddr();
    a.kind = udp ? SOCK_DGRAM : SOCK_STREAM;
    a.proto = udp ? IPPROTO_UDP : IPPROTO_TCP;
    let fam = saFamily(sa);
    let p = mem.cast<u8>(mem.addr(a.bytes));
    if unmap && fam == AF_INET6 && len >= 24 && isMapped4(mem.offset(sa, 8)) {
        saSetFamily(p, AF_INET, 16);
        p[2] = sa[2];
        p[3] = sa[3];
        core.memcpy(mem.offset(p, 4), mem.offset(sa, 20), 4);
        a.len = 16;
        a.family = AF_INET;
        return a;
    }
    let n = len > 128 ? 128 : (len < 0 ? 0 : len);
    core.memcpy(p, sa, n);
    a.len = u32.wrap(n);
    a.family = fam;
    a
}

// forFamily returns a as a socket of family fam can use it: an IPv4
// address becomes IPv4-mapped for an IPv6 (dual-stack) socket.
fn forFamily(view Addr a, i32 fam) : Addr unsafe {
    if fam != AF_INET6 || a.family != AF_INET { return a; }
    var m = emptyAddr();
    let p = mem.cast<u8>(mem.addr(m.bytes));
    let q = mem.cast<u8>(mem.addr(a.bytes));
    saSetFamily(p, AF_INET6, 28);
    p[2] = q[2];
    p[3] = q[3];
    p[18] = 255;
    p[19] = 255;
    core.memcpy(mem.offset(p, 20), mem.offset(q, 4), 4);
    m.len = 28;
    m.family = AF_INET6;
    m.kind = a.kind;
    m.proto = a.proto;
    m
}

// splitHostPort splits "host:port", "[v6]:port" or ":port".
fn splitHostPort(str addr) : (str, str) ! NetError {
    let colon = addr.rfind(":");
    if colon == null { return NetError.BadAddress(addr); }
    var host = addr.sub(0, colon);
    let port = addr.sub(colon + 1, addr.len);
    if host.startsWith("[") && host.endsWith("]") { host = host.sub(1, host.len - 1); }
    else if host.contains(":") { return NetError.BadAddress(addr); }
    if port.isEmpty() { return NetError.BadAddress(addr); }
    (host, port)
}

// resolveAll looks up every address of "host:port", in the system's order.
fn resolveAll(str addr, bool udp, bool passive) : List<Addr> ! NetError unsafe {
    let (host, port) = splitHostPort(addr)?;
    var [6]int hints;
    let hp = mem.cast<i32>(mem.addr(hints));
    hp[0] = passive ? 1 : 0;              // ai_flags: AI_PASSIVE
    hp[1] = 0;                            // ai_family: AF_UNSPEC
    hp[2] = udp ? SOCK_DGRAM : SOCK_STREAM;
    var *u8 res = mem.null<u8>();
    let hostp = host.isEmpty() ? mem.null<u8>() : host.cstr();
    if c_getaddrinfo(hostp, port.cstr(), mem.cast<u8>(mem.addr(hints)), mem.cast<u8>(mem.addr(res))) != 0 || mem.isNull(res) {
        return NetError.BadAddress(addr);
    }
    var out = List<Addr>();
    var cur = res;
    while !mem.isNull(cur) {
        let ai = mem.cast<i32>(cur);
        let sa = mem.cast<*u8>(mem.offset(cur, AI_ADDR_OFF))[0];
        if !mem.isNull(sa) && (ai[1] == AF_INET || ai[1] == AF_INET6) {
            var a = addrFromRaw(sa, int(ai[4]), udp, false);
            a.family = ai[1];
            a.kind = ai[2];
            a.proto = ai[3];
            ref out.push(a);
        }
        cur = mem.cast<*u8>(mem.offset(cur, AI_NEXT_OFF))[0];
    }
    c_freeaddrinfo(res);
    if out.len == 0 { return NetError.BadAddress(addr); }
    out
}

// resolveAddr looks up "host:port" (or "[v6]:port") and returns its first
// address, for UdpSocket.sendTo.
fn resolveAddr(str addr) : Addr ! NetError {
    let all = resolveAll(addr, true, false)?;
    all[0]
}

// lookup returns the IP addresses of host ("example.com", "localhost",
// or an address literal), IPv4 and IPv6, without duplicates.
async fn lookup(str host) : List<str> ! NetError unsafe {
    var h = host;
    if h.startsWith("[") && h.endsWith("]") { h = h.sub(1, h.len - 1); }
    if h.isEmpty() { return NetError.NotFound(host); }
    var [6]int hints;
    let hp = mem.cast<i32>(mem.addr(hints));
    hp[2] = SOCK_STREAM;
    var *u8 res = mem.null<u8>();
    if c_getaddrinfo(h.cstr(), mem.null<u8>(), mem.cast<u8>(mem.addr(hints)), mem.cast<u8>(mem.addr(res))) != 0 || mem.isNull(res) {
        return NetError.NotFound(host);
    }
    var out = List<str>();
    var cur = res;
    while !mem.isNull(cur) {
        let ai = mem.cast<i32>(cur);
        let sa = mem.cast<*u8>(mem.offset(cur, AI_ADDR_OFF))[0];
        if !mem.isNull(sa) && (ai[1] == AF_INET || ai[1] == AF_INET6) {
            var a = addrFromRaw(sa, int(ai[4]), false, false);
            a.family = ai[1];
            let ip = a.ip();
            if !out.contains(ip) { ref out.push(ip); }
        }
        cur = mem.cast<*u8>(mem.offset(cur, AI_NEXT_OFF))[0];
    }
    c_freeaddrinfo(res);
    if out.len == 0 { return NetError.NotFound(host); }
    out
}

// waitFd waits until fd is readable (write false) or writable, for at most
// timeoutNs nanoseconds (0: no limit). A task waits in the scheduler's
// poller, so the thread runs other tasks meanwhile; other threads poll in
// slices of at most 50 ms.
fn waitFd(i32 fd, bool write, int timeoutNs) : void ! NetError unsafe { waitFdUnless(fd, write, timeoutNs, mem.null<int>()) }

// waitFdUnless is waitFd that ends with NetError.Closed once bit 0 of
// *closing is set (a SockBox's use word: see boxClose); closing may be null.
fn waitFdUnless(i32 fd, bool write, int timeoutNs, *int closing) : void ! NetError unsafe {
    let deadline = timeoutNs > 0 ? core.nowNanos() + timeoutNs : 0;
    if core.inTask() {
        let r = core.waitIoUnless(int(fd), write, deadline, closing);
        if r == core.WAKE_OK { return; }
        if r == core.WAKE_TIMEOUT { return NetError.Timeout; }
        if r == core.WAKE_CANCEL { return NetError.Cancelled; }
        if r == core.WAKE_CLOSED { return NetError.Closed; }
    }
    var [2]int pfd; // a pollfd, or a WSAPOLLFD (16 bytes)
    let fds = mem.cast<u8>(mem.addr(pfd));
    loop {
        if core.taskCancelled() { return NetError.Cancelled; }
        if !mem.isNull(closing) && (core.atomicLoad(closing) & 1) != 0 { return NetError.Closed; }
        var slice = 50;
        var last = false;
        if deadline != 0 {
            let left = deadline - core.nowNanos();
            if left <= 0 {
                slice = 0; // one last look before giving up
                last = true;
            } else {
                let ms = (left + 999999) / 1000000;
                if ms < slice { slice = ms; }
            }
        }
        pollSetEv(fds, 0, fd, write);
        let r = c_poll(fds, 1, i32.wrap(slice));
        if r > 0 { return; }
        if r < 0 && !errWouldBlock(sockErr()) { return NetError.Io("poll failed"); }
        if last { return NetError.Timeout; }
    }
}

// SockBox is the shared state behind a Stream, Listener or UdpSocket:
// copies of the handle share it, and the last one closes the socket.
//
// Every call that uses the descriptor holds it for its length (boxEnter,
// boxLeave): close() marks the box closed at once, but the descriptor is
// closed only when the last call in progress ends, so its number cannot be
// reused for another socket under a call still running on another task or
// thread. Calls in progress are woken first (shutdown, then the poller),
// as Go's poll.FD does.
struct SockBox {
    int rc;
    int fd;         // the descriptor; -1 once it is closed
    int use;        // 2 per call in progress, plus 1 once close() was called
    i32 family;
    bool udp;
    int rto;        // read timeout in ns, 0 for none
    int wto;        // write timeout in ns, 0 for none
    *u8 rbuf;       // RBUF_SIZE bytes of read-ahead, allocated on first use
    int rpos;
    int rlen;
    *u8 ssl;        // net.tls's connection once TLS is on, else null
    *SockOptions opts; // a listener's options for the streams it accepts, else null
    int pd;         // the poller's handle on fd (core.ioDesc), 0 until a task needs it
    int gsoOff;     // 1 once the kernel refused a UDP GSO send (Linux)
    int gro;        // 1 once UdpSocket.setGro turned UDP GRO on (Linux)
}

fn boxNew(i32 fd, i32 family, bool udp) : *SockBox unsafe {
    let b = mem.alloc<SockBox>(1);
    mem.write(b, 0, SockBox {
        rc: 1, fd: int(fd), use: 0, family: family, udp: udp, rto: 0, wto: 0,
        rbuf: mem.null<u8>(), rpos: 0, rlen: 0, ssl: mem.null<u8>(), opts: mem.null<SockOptions>(), pd: 0, gsoOff: 0, gro: 0,
    });
    b
}

// boxFd is the descriptor, or -1 once close() was called. Only for a look
// (isClosed, a description): a call that uses it holds it with boxEnter.
fn boxFd(*SockBox b) : i32 unsafe {
    if (core.atomicLoad(mem.addr(b[0].use)) & 1) != 0 { return -1; }
    i32.wrap(core.atomicLoad(mem.addr(b[0].fd)))
}

// boxEnter starts a call on the socket and returns its descriptor, which
// stays open until the matching boxLeave; -1 once close() was called (no
// boxLeave then).
fn boxEnter(*SockBox b) : i32 unsafe {
    let at = mem.addr(b[0].use);
    loop {
        let u = core.atomicLoad(at);
        if (u & 1) != 0 { return -1; }
        if core.atomicCas(at, u, u + 2) { return i32.wrap(core.atomicLoad(mem.addr(b[0].fd))); }
    }
}

// boxLeave ends a call; the last one to end after close() closes the socket.
fn boxLeave(*SockBox b) unsafe {
    if core.atomicAdd(mem.addr(b[0].use), -2) == 3 { boxFinish(b); }
}

// boxWait waits for fd (held with boxEnter) like waitFd, and ends with
// NetError.Closed once close() is called.
fn boxWait(*SockBox b, i32 fd, bool write, int timeoutNs) : void ! NetError unsafe {
    waitFdUnless(fd, write, timeoutNs, mem.addr(b[0].use))
}

// boxSeq is core.ioSeq for fd (held with boxEnter) before a call that may
// block, so that boxWaitSeq after it waits without asking the descriptor
// again; -1 outside a task or for a descriptor the poller does not take.
fn boxSeq(*SockBox b, i32 fd, bool write) : int unsafe {
    if !core.inTask() { return -1; }
    var d = core.atomicLoad(mem.addr(b[0].pd));
    if d == 0 {
        d = core.ioDesc(int(fd));
        if d == 0 { return -1; }
        core.atomicStore(mem.addr(b[0].pd), d);
    }
    core.ioSeq(d, write)
}

// boxWaitSeq waits as boxWait does, for a call that would have blocked
// after boxSeq gave seq.
fn boxWaitSeq(*SockBox b, i32 fd, bool write, int seq, int timeoutNs) : void ! NetError unsafe {
    if seq < 0 { return boxWait(b, fd, write, timeoutNs); }
    let deadline = timeoutNs > 0 ? core.nowNanos() + timeoutNs : 0;
    let r = core.waitIoSeq(core.atomicLoad(mem.addr(b[0].pd)), write, seq, deadline, mem.addr(b[0].use));
    if r == core.WAKE_TIMEOUT { return NetError.Timeout; }
    if r == core.WAKE_CANCEL { return NetError.Cancelled; }
    if r == core.WAKE_CLOSED { return NetError.Closed; }
}

// boxClose marks the socket closed: new calls fail with NetError.Closed.
// Without calls in progress it closes the socket now; otherwise it wakes
// them (shutdown ends blocking reads and writes, the poller wakes waiting
// tasks) and the last one closes it. It holds the socket as a call of its
// own while it wakes them (the closed bit and one call, in one step): a
// woken call that ends on another thread would otherwise close the
// descriptor first, and the shutdown and the poller's close would land on
// whichever socket was given its number next.
fn boxClose(*SockBox b) unsafe {
    let at = mem.addr(b[0].use);
    var u = 0;
    loop {
        u = core.atomicLoad(at);
        if (u & 1) != 0 { return; }
        if core.atomicCas(at, u, u + 3) { break; }
    }
    if u != 0 {
        let fd = i32.wrap(core.atomicLoad(mem.addr(b[0].fd)));
        if !mem.isNull(b[0].ssl) { tls.closeNotifyNow(b[0].ssl); }
        c_shutdown(fd, 2);
        core.pollClose(int(fd));
    }
    boxLeave(b);
}

// boxFinish closes the descriptor (once nothing uses it).
fn boxFinish(*SockBox b) unsafe {
    let fd = core.atomicXchg(mem.addr(b[0].fd), -1);
    if fd < 0 { return; }
    if !mem.isNull(b[0].ssl) {
        tls.closeSsl(b[0].ssl);
        b[0].ssl = mem.null<u8>();
    }
    c_close(i32.wrap(fd));
}

// The largest datagram a receive takes whole.
const DGRAM_MAX = 65536;

fn boxRetain(*SockBox b) unsafe { core.atomicAdd(mem.addr(b[0].rc), 1); }

fn boxRelease(*SockBox b) unsafe {
    if core.atomicAdd(mem.addr(b[0].rc), -1) == 1 {
        boxClose(b);
        if !mem.isNull(b[0].rbuf) { core.free(b[0].rbuf); }
        if !mem.isNull(b[0].opts) {
            mem.drop(b[0].opts, 0);
            mem.free(b[0].opts);
        }
        mem.free(b);
    }
}

fn setOpt(i32 fd, i32 level, i32 name, bool on) : void ! NetError unsafe {
    var i32 v = on ? 1 : 0;
    if c_setsockopt(fd, level, name, mem.cast<u8>(mem.addr(v)), 4) != 0 { return NetError.Io("setsockopt failed"); }
}

fn boxSetOpt(*SockBox b, i32 level, i32 name, bool on) : void ! NetError unsafe {
    let fd = boxEnter(b);
    if fd < 0 { return NetError.Closed; }
    defer boxLeave(b);
    setOpt(fd, level, name, on)
}

fn boxName(*SockBox b, bool peer) : Addr ! NetError unsafe {
    let fd = boxEnter(b);
    if fd < 0 { return NetError.Closed; }
    defer boxLeave(b);
    sockName(fd, peer, b[0].udp)
}

fn sockName(i32 fd, bool peer, bool udp) : Addr ! NetError unsafe {
    if fd < 0 { return NetError.Closed; }
    var raw = emptyAddr();
    raw.len = 128;
    let p = mem.cast<u8>(mem.addr(raw.bytes));
    let r = peer ? c_getpeername(fd, p, mem.addr(raw.len)) : c_getsockname(fd, p, mem.addr(raw.len));
    if r != 0 { return peer ? NetError.Closed : NetError.Io("getsockname failed"); }
    addrFromRaw(p, int(raw.len), udp, true)
}

// rawRead reads at most n bytes into p, waiting for data; 0 at the end of
// the stream.
fn rawRead(*SockBox b, *u8 p, int n) : int ! NetError unsafe {
    let fd = boxEnter(b);
    if fd < 0 { return NetError.Closed; }
    defer boxLeave(b);
    // close() shuts the socket down to wake this: that is not the peer's end
    if !mem.isNull(b[0].ssl) {
        let k = tls.sslRead(b[0].ssl, fd, p, n, b[0].rto)?;
        if k == 0 && boxFd(b) < 0 { return NetError.Closed; }
        return k;
    }
    loop {
        let r = c_recv(fd, p, n, 0);
        if r > 0 { return r; }
        if r == 0 {
            if boxFd(b) < 0 { return NetError.Closed; }
            return 0;
        }
        if !errWouldBlock(sockErr()) { return NetError.Closed; }
        boxWait(b, fd, false, b[0].rto)?;
    }
}

// rawWrite writes between 1 and n bytes of p, waiting until it can.
fn rawWrite(*SockBox b, *u8 p, int n) : int ! NetError unsafe {
    let fd = boxEnter(b);
    if fd < 0 { return NetError.Closed; }
    defer boxLeave(b);
    if n <= 0 { return 0; }
    if !mem.isNull(b[0].ssl) { return tls.sslWrite(b[0].ssl, fd, p, n, b[0].wto); }
    loop {
        let w = c_send(fd, p, n, MSG_NOSIGNAL);
        if w > 0 { return w; }
        if w < 0 && !errWouldBlock(sockErr()) { return NetError.Closed; }
        boxWait(b, fd, true, b[0].wto)?;
    }
}

fn rawWriteAll(*SockBox b, *u8 p, int n) : void ! NetError unsafe {
    var off = 0;
    while off < n { off += rawWrite(b, mem.offset(p, off), n - off)?; }
}

// fill reads more input into the read-ahead buffer; false at the end.
fn fill(*SockBox b) : bool ! NetError unsafe {
    if mem.isNull(b[0].rbuf) { b[0].rbuf = core.malloc(RBUF_SIZE); }
    if b[0].rpos == b[0].rlen {
        b[0].rpos = 0;
        b[0].rlen = 0;
    } else if b[0].rpos > 0 {
        core.memmove(b[0].rbuf, mem.offset(b[0].rbuf, b[0].rpos), b[0].rlen - b[0].rpos);
        b[0].rlen -= b[0].rpos;
        b[0].rpos = 0;
    }
    if b[0].rlen == RBUF_SIZE { return true; }
    let n = rawRead(b, mem.offset(b[0].rbuf, b[0].rlen), RBUF_SIZE - b[0].rlen)?;
    b[0].rlen += n;
    n > 0
}

// appendBytes appends n bytes at p to out with one copy.
fn appendBytes(ref List<u8> out, *u8 p, int n) unsafe {
    if n <= 0 { return; }
    ref out.reserve(n);
    let d = out.asSlice().data();
    core.memcpy(mem.offset(d, out.len), p, n);
    // the list now holds n more bytes: rebuild it over the same buffer
    mem.write(mem.addr(out), 0, List<u8>.fromRaw(d, out.len + n, out.capacity()));
}

// takeInto moves up to n buffered bytes to out and returns how many.
fn takeInto(*SockBox b, ref List<u8> out, int n) : int unsafe {
    var k = b[0].rlen - b[0].rpos;
    if k > n { k = n; }
    if k <= 0 { return 0; }
    appendBytes(ref out, mem.offset(b[0].rbuf, b[0].rpos), k);
    b[0].rpos += k;
    k
}

fn timeoutNs(Duration d) : int { d.nanos > 0 ? d.nanos : 0 }

enum Shutdown { Read, Write, Both }

// Stream is a connected TCP byte stream (TLS too, from net.tls). Copies
// share the connection; it closes when close() is called or the last copy
// goes away.
struct Stream {
    priv *SockBox b;
}

impl Stream {
    // read appends at most max bytes to buf, waiting until some arrive,
    // and returns how many: 0 at the end of the stream. A read of
    // RBUF_SIZE (16 KiB) or more with nothing buffered goes straight into
    // buf, which grows to hold max more bytes first: reuse one buf
    // (clear() it) to read without allocating.
    async fn read(view self, ref List<u8> buf, int max = 65536) : int ! NetError unsafe {
        if max <= 0 { return 0; }
        if self.b[0].rpos == self.b[0].rlen {
            if max >= RBUF_SIZE {
                // large reads skip the read-ahead buffer
                ref buf.reserve(max);
                let d = buf.asSlice().data();
                let n = rawRead(self.b, mem.offset(d, buf.len), max)?;
                // the list now holds n more bytes: rebuild it over the same buffer
                mem.write(mem.addr(buf), 0, List<u8>.fromRaw(d, buf.len + n, buf.capacity()));
                return n;
            }
            if !fill(self.b)? { return 0; }
        }
        takeInto(self.b, ref buf, max)
    }

    // readExact reads exactly n bytes; NetError.Closed if the stream ends first.
    async fn readExact(view self, int n) : List<u8> ! NetError unsafe {
        var out = List<u8>.withCapacity(n);
        while out.len < n {
            if self.b[0].rpos == self.b[0].rlen && !fill(self.b)? { return NetError.Closed; }
            takeInto(self.b, ref out, n - out.len);
        }
        out
    }

    // readExactText reads exactly n bytes as text; NetError.Closed if the
    // stream ends first.
    async fn readExactText(view self, int n) : str ! NetError unsafe {
        var sb = StrBuf.withCapacity(n);
        while sb.len() < n {
            let b = self.b;
            if b[0].rpos == b[0].rlen && !fill(b)? { return NetError.Closed; }
            var k = b[0].rlen - b[0].rpos;
            if k > n - sb.len() { k = n - sb.len(); }
            ref sb.writeBytes(mem.offset(b[0].rbuf, b[0].rpos), k);
            b[0].rpos += k;
        }
        ref sb.take()
    }

    // readLine reads up to the next "\n" and returns the line without its
    // "\n" or "\r\n". A last line without "\n" is returned as it is;
    // NetError.Closed once the stream has ended, and NetError.TooLarge
    // past maxLen bytes.
    async fn readLine(view self, int maxLen = 1048576) : str ! NetError unsafe {
        var line = StrBuf.new();
        loop {
            let b = self.b;
            if b[0].rpos == b[0].rlen && !fill(b)? {
                if line.len() == 0 { return NetError.Closed; }
                return ref line.take();
            }
            let start = mem.offset(b[0].rbuf, b[0].rpos);
            let avail = b[0].rlen - b[0].rpos;
            var i = 0;
            while i < avail && start[i] != 10 { i += 1; }
            if i < avail {
                ref line.writeBytes(start, i);
                b[0].rpos += i + 1;
                var s = ref line.take();
                if s.endsWith("\r") { s = s.sub(0, s.len - 1); }
                return s;
            }
            ref line.writeBytes(start, avail);
            b[0].rpos = b[0].rlen;
            if line.len() > maxLen { return NetError.TooLarge; }
        }
    }

    // readAll reads until the end of the stream.
    async fn readAll(view self) : List<u8> ! NetError unsafe {
        var out = List<u8>();
        loop {
            if self.b[0].rpos == self.b[0].rlen && !fill(self.b)? { return out; }
            takeInto(self.b, ref out, self.b[0].rlen);
        }
    }

    // readText reads until the end of the stream, as text.
    async fn readText(view self) : str ! NetError unsafe {
        var sb = StrBuf.new();
        loop {
            let b = self.b;
            if b[0].rpos == b[0].rlen && !fill(b)? { return ref sb.take(); }
            ref sb.writeBytes(mem.offset(b[0].rbuf, b[0].rpos), b[0].rlen - b[0].rpos);
            b[0].rpos = b[0].rlen;
        }
    }

    // write sends some of data, waiting until the socket takes at least one
    // byte, and returns how many it took.
    async fn write(view self, view List<u8> data) : int ! NetError unsafe {
        rawWrite(self.b, mem.cast<u8>(data.asSlice().data()), data.len)
    }

    // writeAll sends all of data.
    async fn writeAll(view self, view List<u8> data) : void ! NetError unsafe {
        rawWriteAll(self.b, mem.cast<u8>(data.asSlice().data()), data.len)
    }

    // writeText sends the bytes of s.
    async fn writeText(view self, str s) : void ! NetError unsafe { rawWriteAll(self.b, s.cstr(), s.len) }

    // writeRaw sends n bytes at p.
    async unsafe fn writeRaw(view self, *u8 p, int n) : void ! NetError { rawWriteAll(self.b, p, n) }

    // waitReadable waits until data can be read without blocking (or the
    // stream ended) and reports whether it can; false after timeout.
    async fn waitReadable(view self, Duration timeout) : bool ! NetError unsafe {
        let b = self.b;
        if b[0].rpos < b[0].rlen { return true; }
        let fd = boxEnter(b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(b);
        if !mem.isNull(b[0].ssl) && tls.sslPending(b[0].ssl) > 0 { return true; }
        match boxWait(b, fd, false, timeout.nanos > 0 ? timeout.nanos : 1) {
            Ok(v) => true,
            Err(e) => match e {
                Timeout => false,
                _ => { return e; },
            },
        }
    }

    // buffered is the number of bytes already read ahead.
    fn buffered(view self) : int unsafe { self.b[0].rlen - self.b[0].rpos }

    // Timeouts for every later read or write (0.s: wait forever, the default).
    fn setReadTimeout(view self, Duration d) unsafe { self.b[0].rto = timeoutNs(d); }
    fn setWriteTimeout(view self, Duration d) unsafe { self.b[0].wto = timeoutNs(d); }
    fn setTimeout(view self, Duration d) unsafe {
        self.b[0].rto = timeoutNs(d);
        self.b[0].wto = timeoutNs(d);
    }

    // setNoDelay turns Nagle's algorithm off (true, the default for
    // tcpConnect and accept) or on.
    fn setNoDelay(view self, bool on) : void ! NetError unsafe { boxSetOpt(self.b, IPPROTO_TCP, TCP_NODELAY, on) }

    fn setKeepAlive(view self, bool on) : void ! NetError unsafe { boxSetOpt(self.b, SOL_SOCKET, SO_KEEPALIVE, on) }

    // shutdown ends one direction: .Write sends end-of-stream to the peer
    // (after TLS's close_notify) while reading can go on.
    fn shutdown(view self, Shutdown how = .Write) : void ! NetError unsafe {
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        let h = match how { Read => 0, Write => 1, Both => 2 };
        if h != 0 && !mem.isNull(self.b[0].ssl) { tls.shutdownSsl(self.b[0].ssl); }
        if c_shutdown(fd, i32(h)) != 0 { return NetError.Closed; }
    }

    fn localAddr(view self) : Addr ! NetError unsafe { boxName(self.b, false) }
    fn peerAddr(view self) : Addr ! NetError unsafe { boxName(self.b, true) }

    fn isTls(view self) : bool unsafe { !mem.isNull(self.b[0].ssl) }

    // tlsVersion is the negotiated protocol ("TLSv1.3"), or "" without TLS.
    fn tlsVersion(view self) : str unsafe { mem.isNull(self.b[0].ssl) ? "" : tls.sslVersion(self.b[0].ssl) }

    fn isClosed(view self) : bool unsafe { boxFd(self.b) < 0 }

    fn close(view self) unsafe { boxClose(self.b); }

    // rawFd is the socket's descriptor (-1 once closed). Code that calls the
    // system with it while other tasks may close the stream holds it with
    // acquireFd instead.
    fn rawFd(view self) : i32 unsafe { boxFd(self.b) }

    // acquireFd returns the descriptor and keeps it open (close() then
    // leaves closing it to releaseFd); -1, with nothing to release, once
    // the stream is closed. net.tls holds it through its handshake.
    unsafe fn acquireFd(view self) : i32 { boxEnter(self.b) }
    unsafe fn releaseFd(view self) { boxLeave(self.b); }

    // closingFlag is the word whose bit 0 is set once close() is called,
    // for net.waitFdUnless while the descriptor is held.
    unsafe fn closingFlag(view self) : *int { mem.addr(self.b[0].use) }

    // attachSsl makes the stream speak TLS through an established
    // connection (net.tls does this after the handshake); the stream frees
    // it.
    unsafe fn attachSsl(view self, *u8 ssl) { self.b[0].ssl = ssl; }

    // sslHandle is net.tls's connection, or null without TLS.
    unsafe fn sslHandle(view self) : *u8 { self.b[0].ssl }

    fn clone(view self) : Stream unsafe {
        boxRetain(self.b);
        Stream { b: self.b }
    }

    fn drop(ref self) unsafe { boxRelease(self.b); }

    fn format(view self, ref StrBuf b, str spec) unsafe {
        if boxFd(self.b) < 0 {
            ref b.write("Stream(closed)");
            return;
        }
        let peer = boxName(self.b, true);
        match peer {
            Ok(a) => ref b.write("Stream({a})"),
            Err(e) => ref b.write("Stream(?)"),
        }
    }
}

// waitConnected waits for fd's non-blocking connect to end, until
// deadline (0: none), and gives its error, 0 once connected. A readiness
// report can be stale, one meant for the descriptor's last owner (#746):
// the connect has ended once the socket has a peer or an error. A socket
// with neither that is always ready (no connect is under way) is asked
// again after a pause, not in a busy loop.
fn waitConnected(i32 fd, int deadline) : int ! NetError unsafe {
    var pause = 0;
    loop {
        var left = 0;
        if deadline != 0 {
            left = deadline - core.nowNanos();
            if left <= 0 { return NetError.Timeout; }
        }
        waitFd(fd, true, left)?;
        var i32 soErr = 0;
        var u32 n = 4;
        c_getsockopt(fd, SOL_SOCKET, SO_ERROR, mem.cast<u8>(mem.addr(soErr)), mem.addr(n));
        if soErr != 0 { return int(soErr); }
        var raw = emptyAddr();
        raw.len = 128;
        if c_getpeername(fd, mem.cast<u8>(mem.addr(raw.bytes)), mem.addr(raw.len)) == 0 { return 0; }
        backOff(ref pause, deadline)?;
    }
}

const BACKOFF_MIN_NS = 1000000;
const BACKOFF_MAX_NS = 50000000;

// backOff waits a little before a call that gives nothing to wait on is
// tried again: 1 ms the first time (pause 0), then twice the last pause up
// to 50 ms, and never past deadline (0: none). A task leaves its thread
// free meanwhile. As in waitFd, the end of the time and a cancelled task
// are errors.
fn backOff(ref int pause, int deadline) : void ! NetError unsafe {
    let now = core.nowNanos();
    if deadline != 0 && now >= deadline { return NetError.Timeout; }
    pause = pause == 0 ? BACKOFF_MIN_NS : min(pause * 2, BACKOFF_MAX_NS);
    let until = deadline == 0 ? now + pause : min(now + pause, deadline);
    if !core.inTask() {
        sleep(Duration.new(until - now));
        return;
    }
    // not sleep: that unwinds a cancelled task, and the caller has a socket
    // to close
    if core.taskCancelled() { return NetError.Cancelled; }
    var Parker p;
    parkerInit(mem.addr(p));
    let r = parkerWait(mem.addr(p), mem.null<int>(), until, true);
    parkerDone(mem.addr(p));
    if r == core.WAKE_CANCEL { return NetError.Cancelled; }
}

fn streamOf(i32 fd, i32 family) : Stream unsafe { Stream { b: boxNew(fd, family, false) } }

// adoptFd readies a socket this process was handed for std's calls, and
// returns its family; an error when fd is no socket (or not open)
fn adoptFd(int fd) : i32 ! NetError unsafe {
    if fd < 0 || fd > int(i32.max) { return NetError.Io("descriptor {fd} is not a socket"); }
    let s = i32.wrap(fd);
    var raw = emptyAddr();
    raw.len = 128;
    if c_getsockname(s, mem.cast<u8>(mem.addr(raw.bytes)), mem.addr(raw.len)) != 0 {
        return NetError.Io("descriptor {fd} is not a socket (error {sockErr()})");
    }
    sockInit(s);
    setNonBlocking(s);
    saFamily(mem.cast<u8>(mem.addr(raw.bytes)))
}

// streamFromFd takes over a connected stream socket (TCP or Unix domain)
// by its descriptor, such as one a parent handed this program with
// std.os.process's Options.passFds: the Stream closes it.
fn streamFromFd(int fd) : Stream ! NetError unsafe {
    let fam = adoptFd(fd)?;
    streamOf(i32.wrap(fd), fam)
}

// listenerFromFd takes over a listening stream socket by its descriptor,
// as streamFromFd does a connected one.
fn listenerFromFd(int fd) : Listener ! NetError unsafe {
    let fam = adoptFd(fd)?;
    Listener { b: boxNew(i32.wrap(fd), fam, false) }
}

// tcpConnect opens a TCP stream to "host:port", trying each address the
// host has until one answers within timeout (0.s: the system's limit).
// opts are applied to the socket before it connects (see SockOptions).
// When every address fails, the error is the last one's: Refused(addr)
// for a refused connection, Timeout for one the system or timeout gave
// up on, else Io with the system's reason and error number (an
// unreachable network or host, a permission or local address problem).
async fn tcpConnect(str addr, Duration timeout = 10.s, SockOptions opts = {}) : Stream ! NetError unsafe {
    let addrs = resolveAll(addr, false, false)?;
    let deadline = timeout.nanos > 0 ? core.nowNanos() + timeout.nanos : 0;
    var NetError last = NetError.Refused(addr);
    var tried = 0;
    for a in addrs {
        tried += 1;
        let fd = c_socket(a.family, a.kind, a.proto);
        if fd < 0 {
            last = NetError.Io("socket failed (error {sockErr()})");
            continue;
        }
        sockInit(fd);
        match applyOptions(fd, a.family, false, false, opts) {
            Ok(v) => {},
            Err(e) => {
                c_close(fd);
                return e;
            },
        }
        if !opts.bindAddr.isEmpty() {
            match bindLocal(fd, a.family, opts.bindAddr) {
                Ok(v) => {},
                Err(e) => {
                    c_close(fd);
                    last = e;
                    continue;
                },
            }
        }
        setNonBlocking(fd);
        // with another address to try ("localhost": ::1, then 127.0.0.1),
        // a loopback port nobody listens on is refused at once
        if tried < addrs.len() && a.isLoopback() { refuseFast(fd); }
        if c_connect(fd, mem.cast<u8>(mem.addr(a.bytes)), a.len) != 0 {
            let e = sockErr();
            if !errInProgress(e) {
                c_close(fd);
                last = connectError(addr, e);
                continue;
            }
            let soErr = match waitConnected(fd, deadline) {
                Ok(v) => v,
                Err(e) => {
                    c_close(fd);
                    return e;
                },
            };
            if soErr != 0 {
                c_close(fd);
                last = connectError(addr, soErr);
                continue;
            }
        }
        if opts.noDelay { let ignored = setOpt(fd, IPPROTO_TCP, TCP_NODELAY, true); }
        return streamOf(fd, a.family);
    }
    last
}

// connectError is the error for a connect to addr that failed with the
// system's error e: Refused for a refused connection, Timeout when the
// system gave up waiting, else Io naming the reason and the number.
fn connectError(view str addr, int e) : NetError {
    if e == ERR_CONNREFUSED { return NetError.Refused(addr); }
    if e == ERR_TIMEDOUT { return NetError.Timeout; }
    NetError.Io("connect to {addr}: {connectErrorText(e)} (error {e})")
}

fn connectErrorText(int e) : str {
    if e == ERR_NETUNREACH { return "network unreachable"; }
    if e == ERR_HOSTUNREACH { return "no route to host"; }
    if e == ERR_NETDOWN { return "network is down"; }
    if e == ERR_HOSTDOWN { return "host is down"; }
    if e == ERR_CONNRESET { return "connection reset"; }
    if e == ERR_ADDRINUSE { return "address in use"; }
    if e == ERR_ADDRNOTAVAIL { return "address not available"; }
    if e == ERR_AFNOSUPPORT { return "address family not supported"; }
    if e == ERR_ACCES || e == ERR_PERM { return "permission denied"; }
    "connect failed"
}

// bindLocal binds a socket about to connect to a local "host:port" of its
// family (port 0: any).
fn bindLocal(i32 fd, i32 family, str local) : void ! NetError unsafe {
    for a in resolveAll(local, false, true)? {
        let b = forFamily(a, family);
        if b.family != family { continue; }
        if c_bind(fd, mem.cast<u8>(mem.addr(b.bytes)), b.len) == 0 { return; }
        return NetError.Io("cannot bind {local} (error {sockErr()})");
    }
    NetError.BadAddress(local)
}

// bindSocket makes a bound (and for TCP, listening) non-blocking socket.
// An empty host binds every interface: IPv6 and IPv4 on one socket where
// the system allows it, else IPv4 only.
fn bindSocket(str addr, bool udp, int backlog, view SockOptions opts) : *SockBox ! NetError unsafe {
    let (host, port) = splitHostPort(addr)?;
    var cands = List<Addr>();
    if host.isEmpty() {
        match resolveAll("[::]:{port}", udp, true) {
            Ok(l) => ref cands.append(l),
            Err(e) => {},
        }
        ref cands.append(resolveAll("0.0.0.0:{port}", udp, true)?);
    } else {
        cands = resolveAll(addr, udp, true)?;
    }
    var NetError last = NetError.Io("cannot bind {addr}");
    for a in cands {
        let fd = c_socket(a.family, a.kind, a.proto);
        if fd < 0 { continue; }
        sockInit(fd);
        if a.family == AF_INET6 && host.isEmpty() && opts.v6Only == null { let ignored2 = setOpt(fd, IPPROTO_IPV6, IPV6_V6ONLY, false); }
        match applyOptions(fd, a.family, udp, true, opts) {
            Ok(v) => {},
            Err(e) => {
                c_close(fd);
                last = e;
                continue;
            },
        }
        if c_bind(fd, mem.cast<u8>(mem.addr(a.bytes)), a.len) != 0 || (!udp && c_listen(fd, i32.wrap(backlog)) != 0) {
            c_close(fd);
            continue;
        }
        setNonBlocking(fd);
        return boxNew(fd, a.family, udp);
    }
    last
}

// Listener accepts TCP streams. Copies share the socket.
struct Listener {
    priv *SockBox b;
}

// tcpListen listens for TCP streams on "host:port"; ":8080" is every
// interface and port 0 picks a free port (see Listener.port). opts are
// applied before the socket binds; accepted streams take noDelay,
// keepAlive, linger and the buffer sizes from them too.
fn tcpListen(str addr, int backlog = 128, SockOptions opts = {}) : Listener ! NetError {
    let b = bindSocket(addr, false, backlog, opts)?;
    unsafe {
        b[0].opts = mem.alloc<SockOptions>(1);
        mem.write(b[0].opts, 0, opts);
    }
    Listener { b: b }
}

impl Listener {
    // accept waits for the next client, at most timeout (0.s: forever).
    async fn accept(view self, Duration timeout = 0.s) : Stream ! NetError unsafe {
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        loop {
            var raw = emptyAddr();
            raw.len = 128;
            let c = c_accept(fd, mem.cast<u8>(mem.addr(raw.bytes)), mem.addr(raw.len));
            if c >= 0 {
                sockInit(c);
                setNonBlocking(c);
                let o = self.b[0].opts;
                if mem.isNull(o) || o[0].noDelay { let ignored = setOpt(c, IPPROTO_TCP, TCP_NODELAY, true); }
                if !mem.isNull(o) { let ignored2 = applyAccepted(c, o[0]); }
                return streamOf(c, self.b[0].family);
            }
            let e = sockErr();
            if boxFd(self.b) < 0 { return NetError.Closed; }
            if !errWouldBlock(e) { return NetError.Io("accept failed (error {e})"); }
            boxWait(self.b, fd, false, timeoutNs(timeout))?;
        }
    }

    // port is the bound port (useful after listening on port 0).
    fn port(view self) : int unsafe {
        match boxName(self.b, false) {
            Ok(a) => a.port(),
            Err(e) => 0,
        }
    }

    fn localAddr(view self) : Addr ! NetError unsafe { boxName(self.b, false) }

    fn close(view self) unsafe { boxClose(self.b); }

    // rawFd is the socket's descriptor (-1 once closed), to hand to a child
    // (std.os.process's Options.passFds), which takes it over with
    // listenerFromFd.
    fn rawFd(view self) : i32 unsafe { boxFd(self.b) }

    fn clone(view self) : Listener unsafe {
        boxRetain(self.b);
        Listener { b: self.b }
    }

    fn drop(ref self) unsafe { boxRelease(self.b); }
}

// Datagram is one received UDP datagram and its sender.
struct Datagram {
    List<u8> data;
    Addr from;
}

// UdpSocket sends and receives raw datagrams. Copies share the socket.
struct UdpSocket {
    priv *SockBox b;
}

// udpBind opens a UDP socket on "host:port" (":0" for any free port),
// with opts applied before it binds.
fn udpBind(str addr, SockOptions opts = {}) : UdpSocket ! NetError {
    UdpSocket { b: bindSocket(addr, true, 0, opts)? }
}

// udpConnect opens a UDP socket connected to "host:port", the first of
// its addresses that takes the connect: send and recv then talk to that
// peer only (the system drops datagrams from anyone else), and an ICMP
// port unreachable from it fails the next send or recv with
// NetError.Refused(addr), on Windows too, so a dead server is noticed at
// once instead of after a timeout. The local side is a free port unless
// opts.bindAddr names one. sendTo and recvFrom still work, to and from
// that peer.
fn udpConnect(str addr, SockOptions opts = {}) : UdpSocket ! NetError unsafe {
    let addrs = resolveAll(addr, true, false)?;
    var NetError last = NetError.BadAddress(addr);
    for a in addrs {
        let fd = c_socket(a.family, a.kind, a.proto);
        if fd < 0 {
            last = NetError.Io("socket failed (error {sockErr()})");
            continue;
        }
        sockInit(fd);
        match applyOptions(fd, a.family, true, false, opts) {
            Ok(v) => {},
            Err(e) => {
                c_close(fd);
                return e;
            },
        }
        if !opts.bindAddr.isEmpty() {
            match bindLocal(fd, a.family, opts.bindAddr) {
                Ok(v) => {},
                Err(e) => {
                    c_close(fd);
                    last = e;
                    continue;
                },
            }
        }
        // a datagram connect only records the peer: it does not wait
        if c_connect(fd, mem.cast<u8>(mem.addr(a.bytes)), a.len) != 0 {
            last = connectError(addr, sockErr());
            c_close(fd);
            continue;
        }
        setNonBlocking(fd);
        return UdpSocket { b: boxNew(fd, a.family, true) };
    }
    last
}

// udpRefused says whether e, from a send or receive on a connected UDP
// socket, is the peer's port unreachable: ECONNREFUSED on Linux and
// macOS, WSAECONNRESET on Windows.
fn udpRefused(int e) : bool { e == ERR_CONNREFUSED || e == ERR_CONNRESET }

impl UdpSocket {
    // connect makes the socket talk to `to` only (see net.udpConnect):
    // send and recv go to and come from it, and its port unreachable
    // fails them with Refused. A later connect changes the peer.
    fn connect(view self, view Addr to) : void ! NetError unsafe {
        let a = forFamily(to, self.b[0].family);
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        if c_connect(fd, mem.cast<u8>(mem.addr(a.bytes)), a.len) != 0 { return connectError("{to}", sockErr()); }
    }

    // peerAddr is the address a connected socket talks to.
    fn peerAddr(view self) : Addr ! NetError unsafe { boxName(self.b, true) }

    // send sends data as one datagram to the connected peer and returns
    // its length; Refused when an earlier datagram found its port closed.
    async fn send(view self, view List<u8> data) : int ! NetError unsafe {
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        loop {
            let seq = boxSeq(self.b, fd, true);
            let w = c_send(fd, mem.cast<u8>(data.asSlice().data()), data.len, MSG_NOSIGNAL);
            if w >= 0 { return w; }
            let err = sockErr();
            if !errWouldBlock(err) { return self.connectedError("send", err); }
            boxWaitSeq(self.b, fd, true, seq, self.b[0].wto)?;
        }
    }

    // recv waits for the next datagram from the connected peer, at most
    // timeout (0.s: forever), puts it in buf in place of what buf held and
    // returns its length. buf's storage is reused as by recvInto. Refused
    // when the peer's port is closed (an ICMP port unreachable came back).
    async fn recv(view self, ref List<u8> buf, Duration timeout = 0.s) : int ! NetError unsafe {
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        if buf.capacity() < DGRAM_MAX { ref buf.reserve(DGRAM_MAX - buf.len); }
        let p = buf.asSlice().data();
        let cap = buf.capacity();
        loop {
            let seq = boxSeq(self.b, fd, false);
            let n = c_recv(fd, p, DGRAM_MAX, 0);
            let err = sockErr();
            if n >= 0 {
                mem.write(mem.addr(buf), 0, List<u8>.fromRaw(p, n, cap));
                return n;
            }
            if !errWouldBlock(err) { return self.connectedError("recv", err); }
            boxWaitSeq(self.b, fd, false, seq, timeoutNs(timeout))?;
        }
    }

    priv fn connectedError(view self, str op, int err) : NetError unsafe {
        if boxFd(self.b) < 0 { return NetError.Closed; }
        let peer = match boxName(self.b, true) {
            Ok(a) => "{a}",
            Err(e) => "?",
        };
        if udpRefused(err) { return NetError.Refused(peer); }
        NetError.Io("{op} to {peer} failed (error {err})")
    }

    // sendTo sends data as one datagram to `to` (see net.resolveAddr).
    async fn sendTo(view self, view List<u8> data, view Addr to) : int ! NetError unsafe {
        let a = forFamily(to, self.b[0].family);
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        loop {
            let seq = boxSeq(self.b, fd, true);
            let w = c_sendto(fd, mem.cast<u8>(data.asSlice().data()), data.len, MSG_NOSIGNAL, mem.cast<u8>(mem.addr(a.bytes)), a.len);
            if w >= 0 { return w; }
            if !errWouldBlock(sockErr()) { return NetError.Io("sendto {to} failed"); }
            boxWaitSeq(self.b, fd, true, seq, self.b[0].wto)?;
        }
    }

    // recvFrom waits for the next datagram, at most timeout (0.s: forever).
    async fn recvFrom(view self, Duration timeout = 0.s) : Datagram ! NetError unsafe {
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        loop {
            var raw = emptyAddr();
            raw.len = 128;
            let seq = boxSeq(self.b, fd, false);
            // the worker's scratch buffer (nothing between the receive and
            // the copy yields, and no atomic operation takes it), taken
            // after any wait since the task may have moved threads; outside
            // a worker, one of its own. Not a zeroed 64 KiB array (#294).
            var p = core.scratch64k();
            let own = mem.isNull(p);
            if own { p = core.malloc(DGRAM_MAX); }
            let n = c_recvfrom(fd, p, DGRAM_MAX, 0, mem.cast<u8>(mem.addr(raw.bytes)), mem.addr(raw.len));
            let err = sockErr();
            if n >= 0 {
                // one allocation of the datagram's size and one copy into
                // it, the list made over it (appending to an empty list
                // and handing that over cost a second of each)
                let q = mem.alloc<u8>(max(n, 1));
                core.memcpy(q, p, n);
                if own { core.free(p); }
                return Datagram { data: List<u8>.fromRaw(q, n, max(n, 1)), from: addrFromRaw(mem.cast<u8>(mem.addr(raw.bytes)), int(raw.len), true, true) };
            }
            if own { core.free(p); }
            if !errWouldBlock(err) {
                // Windows reports an ICMP port unreachable for an earlier
                // sendTo as WSAECONNRESET here; that datagram is gone, wait on
                if err == 10054 { continue; }
                if boxFd(self.b) < 0 { return NetError.Closed; }
                return NetError.Io("recvfrom failed");
            }
            boxWaitSeq(self.b, fd, false, seq, timeoutNs(timeout))?;
        }
    }

    // recvInto waits for the next datagram, at most timeout (0.s: forever),
    // puts it in buf in place of what buf held and returns its sender. buf's
    // storage is reused (it grows once to 64 KiB, the largest datagram), so
    // a loop that keeps one buf allocates nothing per datagram, where
    // recvFrom returns a new list each time.
    async fn recvInto(view self, ref List<u8> buf, Duration timeout = 0.s) : Addr ! NetError unsafe {
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        if buf.capacity() < DGRAM_MAX { ref buf.reserve(DGRAM_MAX - buf.len); }
        let p = buf.asSlice().data();
        let cap = buf.capacity();
        loop {
            var raw = emptyAddr();
            raw.len = 128;
            let seq = boxSeq(self.b, fd, false);
            let n = c_recvfrom(fd, p, DGRAM_MAX, 0, mem.cast<u8>(mem.addr(raw.bytes)), mem.addr(raw.len));
            let err = sockErr();
            if n >= 0 {
                // the list now holds the n bytes received over its own storage
                mem.write(mem.addr(buf), 0, List<u8>.fromRaw(p, n, cap));
                return addrFromRaw(mem.cast<u8>(mem.addr(raw.bytes)), int(raw.len), true, true);
            }
            if !errWouldBlock(err) {
                // Windows reports an ICMP port unreachable for an earlier
                // sendTo as WSAECONNRESET here; that datagram is gone, wait on
                if err == 10054 { continue; }
                if boxFd(self.b) < 0 { return NetError.Closed; }
                return NetError.Io("recvfrom failed");
            }
            boxWaitSeq(self.b, fd, false, seq, timeoutNs(timeout))?;
        }
    }

    // recvBatch waits, at most timeout (0.s: forever), for datagrams and
    // fills b with as many as are waiting, up to its capacity, in place of
    // what it held; it returns how many (at least one). See Datagrams.
    async fn recvBatch(view self, ref Datagrams b, Duration timeout = 0.s) : int ! NetError unsafe {
        b.n = 0;
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        loop {
            let seq = boxSeq(self.b, fd, false);
            let n = dgRecv(fd, ref b, self.b);
            if n > 0 {
                b.n = n;
                return n;
            }
            if !errWouldBlock(sockErr()) {
                if boxFd(self.b) < 0 { return NetError.Closed; }
                return NetError.Io("recvmmsg failed (error {sockErr()})");
            }
            boxWaitSeq(self.b, fd, false, seq, timeoutNs(timeout))?;
        }
    }

    // sendBatch sends every datagram b holds, each to its address,
    // waiting while the socket's buffer is full, and returns how many it
    // sent (b.len()).
    async fn sendBatch(view self, view Datagrams b) : int ! NetError unsafe {
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        var at = 0;
        while at < b.n {
            let seq = boxSeq(self.b, fd, true);
            let k = dgSend(fd, b, at, self.b);
            if k > 0 {
                at += k;
                continue;
            }
            if !errWouldBlock(sockErr()) {
                if boxFd(self.b) < 0 { return NetError.Closed; }
                return NetError.Io("sendmmsg failed (error {sockErr()})");
            }
            boxWaitSeq(self.b, fd, true, seq, self.b[0].wto)?;
        }
        at
    }

    // trySendBatch is sendBatch from datagram `from` on without waiting,
    // for code that cannot (std.net.quic sends under a lock): it sends
    // as many as the socket's buffer takes and returns how many went, 0
    // when the buffer is full.
    fn trySendBatch(view self, view Datagrams b, int from = 0) : int ! NetError unsafe {
        if from < 0 || from >= b.n { return 0; }
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        let k = dgSend(fd, b, from, self.b);
        if k > 0 { return k; }
        if errWouldBlock(sockErr()) { return 0; }
        if boxFd(self.b) < 0 { return NetError.Closed; }
        NetError.Io("sendmmsg failed (error {sockErr()})")
    }

    // tryRecvInto takes the next waiting datagram without waiting, for a
    // loop polled on a game's main thread: it puts the datagram in buf in
    // place of what buf held (buf's storage is reused, as by recvInto) and
    // returns its sender, or null when none is waiting. On Windows an ICMP
    // port unreachable for an earlier sendTo is skipped, as recvFrom does.
    fn tryRecvInto(view self, ref List<u8> buf) : Addr? ! NetError unsafe {
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        if buf.capacity() < DGRAM_MAX { ref buf.reserve(DGRAM_MAX - buf.len); }
        let p = buf.asSlice().data();
        let cap = buf.capacity();
        loop {
            var raw = emptyAddr();
            raw.len = 128;
            let n = c_recvfrom(fd, p, DGRAM_MAX, 0, mem.cast<u8>(mem.addr(raw.bytes)), mem.addr(raw.len));
            let err = sockErr();
            if n >= 0 {
                mem.write(mem.addr(buf), 0, List<u8>.fromRaw(p, n, cap));
                return addrFromRaw(mem.cast<u8>(mem.addr(raw.bytes)), int(raw.len), true, true);
            }
            if errWouldBlock(err) { return null; }
            if err == 10054 { continue; }
            if boxFd(self.b) < 0 { return NetError.Closed; }
            return NetError.Io("recvfrom failed (error {err})");
        }
    }

    // trySendTo sends the n bytes at p as one datagram to `to` without
    // waiting: false when the socket's buffer is full (the datagram is
    // dropped, as a full network would drop it).
    unsafe fn trySendTo(view self, *u8 p, int n, view Addr to) : bool ! NetError {
        let a = forFamily(to, self.b[0].family);
        let fd = boxEnter(self.b);
        if fd < 0 { return NetError.Closed; }
        defer boxLeave(self.b);
        let w = c_sendto(fd, p, n, MSG_NOSIGNAL, mem.cast<u8>(mem.addr(a.bytes)), a.len);
        if w >= 0 { return true; }
        let err = sockErr();
        if errWouldBlock(err) { return false; }
        if boxFd(self.b) < 0 { return NetError.Closed; }
        NetError.Io("sendto {to} failed (error {err})")
    }

    // setBroadcast allows sending to broadcast addresses.
    fn setBroadcast(view self, bool on) : void ! NetError unsafe { boxSetOpt(self.b, SOL_SOCKET, SO_BROADCAST, on) }

    // setBufferSizes asks the system for receive and send buffers of the
    // given sizes in bytes (0 keeps one), for protocols that keep many
    // datagrams in flight (std.net.quic). The system may grant less.
    fn setBufferSizes(view self, int recv, int send) unsafe {
        let fd = boxEnter(self.b);
        if fd < 0 { return; }
        defer boxLeave(self.b);
        if recv > 0 {
            var i32 v = i32.wrap(recv);
            c_setsockopt(fd, SOL_SOCKET, SO_RCVBUF, mem.cast<u8>(mem.addr(v)), 4);
        }
        if send > 0 {
            var i32 v = i32.wrap(send);
            c_setsockopt(fd, SOL_SOCKET, SO_SNDBUF, mem.cast<u8>(mem.addr(v)), 4);
        }
    }

    // setGro asks the system to hand recvBatch datagrams of one flow
    // coalesced (UDP GRO, Linux 5.0 and later): one buffer of up to 64 KiB
    // per run of same-sized datagrams from one sender, which recvBatch
    // splits back into its datagrams, so a bulk receiver makes far fewer
    // trips through the kernel. It returns whether GRO is on; elsewhere it
    // is always false and nothing changes. With GRO on, receive with
    // recvBatch only: recvFrom would get a run as one datagram.
    fn setGro(view self, bool on) : bool unsafe {
        let fd = boxEnter(self.b);
        if fd < 0 { return false; }
        defer boxLeave(self.b);
        let ok = udpSetGro(fd, on);
        core.atomicStore(mem.addr(self.b[0].gro), ok && on ? 1 : 0);
        ok && on
    }

    // rawFd is the socket's descriptor (-1 once closed), for code that
    // drives it with net's own calls (std.net.quic reads into one buffer).
    // Such code holds it with acquireFd while other tasks may close it.
    fn rawFd(view self) : i32 unsafe { boxFd(self.b) }

    // acquireFd returns the descriptor and keeps it open (close() then
    // leaves closing it to releaseFd); -1, with nothing to release, once
    // the socket is closed.
    unsafe fn acquireFd(view self) : i32 { boxEnter(self.b) }
    unsafe fn releaseFd(view self) { boxLeave(self.b); }

    // waitFd waits until fd, held with acquireFd, is readable (write
    // false) or writable, at most timeoutNs (0: no limit); NetError.Closed
    // once close() is called.
    unsafe fn waitFd(view self, i32 fd, bool write, int timeoutNs) : void ! NetError { boxWait(self.b, fd, write, timeoutNs) }

    fn port(view self) : int unsafe {
        match boxName(self.b, false) {
            Ok(a) => a.port(),
            Err(e) => 0,
        }
    }

    fn localAddr(view self) : Addr ! NetError unsafe { boxName(self.b, false) }

    fn close(view self) unsafe { boxClose(self.b); }

    fn clone(view self) : UdpSocket unsafe {
        boxRetain(self.b);
        UdpSocket { b: self.b }
    }

    fn drop(ref self) unsafe { boxRelease(self.b); }
}

// ================================================================ datagram batches
//
// Datagrams holds a batch of datagrams in buffers it allocates once:
// UdpSocket.recvBatch fills it with as many as are waiting and
// sendBatch sends all it holds, one system call for the lot where the
// system has one (recvmmsg and sendmmsg on Linux; on OSMX the socket's
// ring with netd, filled or emptied in one go; one call a datagram
// elsewhere). Reused for every batch, it allocates nothing more, so a
// packet path (a tunnel, a game server) can receive, rewrite in place and
// send without a List per datagram.
//
//   var batch = net.Datagrams.new(64);           // 64 datagrams of up to 2048 bytes
//   let n = await sock.recvBatch(ref batch)?;     // waits for at least one
//   for i in 0..n { handle(batch.bytes(i), batch.from(i)); }
//
//   ref out.clear();
//   ref out.push(reply, to);                      // or slot / commit to fill in place
//   await sock.sendBatch(out)?;

// a slot's peer address: sockaddr bytes (as Addr.bytes holds them)
const DG_NAME = 128;
// struct mmsghdr (a struct msghdr and the received length) and struct
// iovec, the same on x86-64 and arm64 Linux
const DG_HDR = 64;
const DG_IOV = 16;
// a control message (UDP GSO's segment size) and a word of bookkeeping
const DG_CTL = 32;

struct Datagrams {
    priv *u8 base;      // one allocation: data, names, lengths, headers
    priv int cap;       // slots
    priv int slotSize;  // bytes a slot holds
    priv int n;         // datagrams held
    // UDP GRO (UdpSocket.setGro): groCap buffers of GRO_SIZE bytes that
    // recvmmsg fills with coalesced runs, groN of them received; the
    // datagrams of runs from groAt (at byte groOff of it) on are still to
    // be handed out, by the next recvBatch when this one had no room
    priv *u8 gro;
    priv int groCap;
    priv int groN;
    priv int groAt;
    priv int groOff;

    // new makes room for count datagrams of up to size bytes each (2048
    // by default: an Ethernet-sized packet and then some; a larger
    // received datagram is cut to size).
    fn new(int count, int size = 2048) : Datagrams unsafe {
        if count < 1 { panic("Datagrams.new: count {count} is less than 1"); }
        if size < 1 { panic("Datagrams.new: size {size} is less than 1"); }
        let sz = (size + 15) & -16;
        let total = count * (sz + DG_NAME + 8 + 8 + DG_HDR + DG_IOV + DG_CTL);
        Datagrams { base: mem.allocZeroed<u8>(total), cap: count, slotSize: size, n: 0, gro: mem.null<u8>(), groCap: 0, groN: 0, groAt: 0, groOff: 0 }
    }

    // len is the number of datagrams held; capacity the most it holds;
    // size the bytes one holds.
    fn len(view self) : int { self.n }
    fn capacity(view self) : int { self.cap }
    fn size(view self) : int { self.slotSize }

    // clear empties the batch (for filling with push).
    fn clear(ref self) { self.n = 0; }

    // bytes is datagram i's contents, valid until the batch changes.
    fn bytes(view self, int i) : Slice<u8> unsafe { Slice<u8>.fromRaw(dgData(self, core.checkIndex(i, self.n)), dgLens(self)[i]) }

    // from is the address datagram i came from (or goes to).
    fn from(view self, int i) : Addr unsafe {
        let k = core.checkIndex(i, self.n);
        addrFromRaw(dgName(self, k), dgNameLens(self)[k], true, true)
    }

    // push adds a copy of data, to be sent to `to`; false when the batch
    // is full. Data longer than size panics.
    fn push(ref self, view List<u8> data, view Addr to) : bool unsafe {
        if self.n == self.cap { return false; }
        if data.len > self.slotSize { panic("Datagrams.push: {data.len} bytes, more than the batch's {self.slotSize}"); }
        let p = ref self.slot();
        if data.len > 0 { core.memcpy(p, data.asSlice().data(), data.len); }
        ref self.commit(data.len, to);
        true
    }

    // slot is the buffer of the next datagram (size bytes), to fill in
    // place before commit adds it; null when the batch is full.
    unsafe fn slot(ref self) : *u8 {
        if self.n == self.cap { return mem.null<u8>(); }
        dgData(self, self.n)
    }

    // commit adds the n bytes written to slot() as the next datagram, to
    // be sent to `to`.
    unsafe fn commit(ref self, int n, view Addr to) {
        if self.n == self.cap { panic("Datagrams.commit: the batch is full"); }
        if n < 0 || n > self.slotSize { panic("Datagrams.commit: {n} bytes do not fit a slot of {self.slotSize}"); }
        let k = self.n;
        dgLens(self)[k] = n;
        let a = mem.cast<u8>(mem.addr(to.bytes));
        let l = int(to.len) > DG_NAME ? DG_NAME : int(to.len);
        core.memcpy(dgName(self, k), a, l);
        dgNameLens(self)[k] = l;
        self.n = k + 1;
    }

    // setLen changes datagram i's length (after rewriting it in place,
    // up to size bytes), keeping its address: a received batch sent back.
    unsafe fn setLen(ref self, int i, int n) {
        let k = core.checkIndex(i, self.n);
        if n < 0 || n > self.slotSize { panic("Datagrams.setLen: {n} bytes do not fit a slot of {self.slotSize}"); }
        dgLens(self)[k] = n;
    }

    // ptr is datagram i's buffer (size bytes), to read or rewrite in place.
    unsafe fn ptr(view self, int i) : *u8 { dgData(self, core.checkIndex(i, self.n)) }

    fn clone(view self) : Datagrams unsafe {
        var c = Datagrams.new(self.cap, self.slotSize);
        let sz = (self.slotSize + 15) & -16;
        core.memcpy(c.base, self.base, self.cap * (sz + DG_NAME + 16));
        c.n = self.n;
        c
    }

    fn drop(ref self) unsafe {
        if !mem.isNull(self.base) { mem.free(self.base); }
        self.base = mem.null<u8>();
        if !mem.isNull(self.gro) { mem.free(self.gro); }
        self.gro = mem.null<u8>();
    }
}

// the regions of a Datagrams' allocation: cap slots of data, then the
// names, the data lengths, the name lengths, the headers, the iovecs and
// the control buffers
fn dgSlot(view Datagrams b) : int { (b.slotSize + 15) & -16 }
fn dgData(view Datagrams b, int i) : *u8 unsafe { mem.offset(b.base, i * dgSlot(b)) }
fn dgName(view Datagrams b, int i) : *u8 unsafe { mem.offset(b.base, b.cap * dgSlot(b) + i * DG_NAME) }
fn dgLens(view Datagrams b) : *int unsafe { mem.cast<int>(mem.offset(b.base, b.cap * (dgSlot(b) + DG_NAME))) }
fn dgNameLens(view Datagrams b) : *int unsafe { mem.cast<int>(mem.offset(b.base, b.cap * (dgSlot(b) + DG_NAME + 8))) }
fn dgHdr(view Datagrams b, int i) : *u8 unsafe { mem.offset(b.base, b.cap * (dgSlot(b) + DG_NAME + 16) + i * DG_HDR) }
fn dgIov(view Datagrams b, int i) : *u8 unsafe { mem.offset(b.base, b.cap * (dgSlot(b) + DG_NAME + 16 + DG_HDR) + i * DG_IOV) }
fn dgCtl(view Datagrams b, int i) : *u8 unsafe { mem.offset(b.base, b.cap * (dgSlot(b) + DG_NAME + 16 + DG_HDR + DG_IOV) + i * DG_CTL) }

// dgRecvLoop receives into slots 0.. of b with one recvfrom a datagram,
// until the batch is full or none is waiting: the batch receive of the
// systems without recvmmsg. It returns the count, or -1 (with the
// error in sockErr) when not even one came.
fn dgRecvLoop(i32 fd, ref Datagrams b) : int unsafe {
    var k = 0;
    while k < b.cap {
        var u32 nl = u32(DG_NAME);
        var n = c_recvfrom(fd, dgData(b, k), b.slotSize, 0, dgName(b, k), mem.addr(nl));
        if n < 0 {
            let e = sockErr();
            // Windows reports an ICMP port unreachable for an earlier
            // send as WSAECONNRESET; that datagram is gone, read on
            if e == 10054 { continue; }
            // and a datagram cut to the buffer as WSAEMSGSIZE
            if e == 10040 {
                n = b.slotSize;
            } else {
                return k > 0 ? k : -1;
            }
        }
        dgLens(b)[k] = n > b.slotSize ? b.slotSize : n;
        dgNameLens(b)[k] = int(nl);
        k += 1;
    }
    k
}

// dgSendLoop sends datagrams from..b.len of b with one sendto each, as
// far as the socket takes them, and returns how many went (-1 with the
// error in sockErr when none did).
fn dgSendLoop(i32 fd, view Datagrams b, int from, i32 fam) : int unsafe {
    var k = from;
    while k < b.n {
        let to = forFamily(addrFromRaw(dgName(b, k), dgNameLens(b)[k], true, false), fam);
        let w = c_sendto(fd, dgData(b, k), dgLens(b)[k], MSG_NOSIGNAL, mem.cast<u8>(mem.addr(to.bytes)), to.len);
        if w < 0 { return k > from ? k - from : -1; }
        k += 1;
    }
    k - from
}
