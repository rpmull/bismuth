// ws: WebSocket (RFC 6455) clients and servers, over net streams.
//
//   let sock = await ws.connect("ws://localhost:8080/chat")?;   // wss:// for TLS
//   await sock.send("hello")?;
//   match await sock.recv()? {
//       Text(t) => print(t),
//       Binary(b) => print("{b.len} bytes"),
//   }
//   await sock.close()?;
//
// Servers accept sockets through http.Server.websocket(pattern, handler).
// Pings are answered, fragmented messages joined, and a close frame from
// the peer is answered and ends recv with WsError.Closed. Also here: the
// SHA-1 and base64 the handshake needs.

import std.net;
import std.net.http;
import std.net.tls;
import std.rand;

enum WsError {
    from net.NetError,
    from http.HttpError,
    Handshake(str why),
    Protocol(str why),
    Closed(int code, str reason),
    TooLarge,
}

// Message is one complete WebSocket message.
enum Message {
    Text(str text),
    Binary(List<u8> data),
}

// Options for connect. Every field has a default.
struct Options {
    List<str> protocols = [];           // Sec-WebSocket-Protocol values to offer
    http.Headers headers = http.Headers.new(); // extra handshake headers
    Duration timeout = 10.s;
    tls.Options tlsOptions = {};        // for wss
    str proxy = "";                     // an HTTP proxy, "http://host:port"
    int maxMessage = 67108864;          // larger messages fail with TooLarge
}

const OP_CONT = 0;
const OP_TEXT = 1;
const OP_BINARY = 2;
const OP_CLOSE = 8;
const OP_PING = 9;
const OP_PONG = 10;
const ACCEPT_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

// Socket is an open WebSocket. Copies share it; one task may receive while
// others send.
struct Socket {
    priv net.Stream s;
    priv bool client;       // clients mask what they send
    priv Atomic<int> wlock; // one frame at a time
    priv Atomic<int> closing; // set once this side has sent its close frame
    priv int maxMessage;
    str protocol = "";      // the subprotocol the server chose, if any
}

fn socketOf(net.Stream s, bool client, int maxMessage) : Socket {
    Socket { s: s, client: client, wlock: Atomic<int>(0), closing: Atomic<int>(0), maxMessage: maxMessage }
}

// acceptKey is Sec-WebSocket-Accept for a Sec-WebSocket-Key.
fn acceptKey(str key) : str { base64Encode(sha1("{key}{ACCEPT_GUID}".bytes())) }

fn nextRandom() : u64 unsafe {
    let cell = mem.cast<int>(core.static<[1]int>("ws.seed"));
    let n = core.atomicAdd(cell, 1);
    var r = rand.Rng.new(u64.wrap(core.nowNanos()) ^ (u64.wrap(n) * 0x9e3779b97f4a7c15));
    ref r.next()
}

// connect opens a WebSocket to a ws:// or wss:// URL.
async fn connect(str url, Options opts = {}) : Socket ! WsError {
    let u = http.parseUrl(url)?;
    if u.scheme != "ws" && u.scheme != "wss" { return WsError.Handshake("not a ws:// or wss:// URL: {url}"); }
    var req = http.Request { url: url, timeout: opts.timeout, tlsOptions: opts.tlsOptions, proxy: opts.proxy };
    let s = await http.dialUrl(req, u)?;
    s.setTimeout(opts.timeout);
    var keyBytes = List<u8>();
    let r1 = nextRandom();
    let r2 = nextRandom();
    for i in 0..8 { ref keyBytes.push(u8.wrap(r1 >> u64(i * 8))); }
    for i in 0..8 { ref keyBytes.push(u8.wrap(r2 >> u64(i * 8))); }
    let key = base64Encode(keyBytes);
    var b = StrBuf.new();
    ref b.write("GET {u.target()} HTTP/1.1\r\nHost: {u.authority()}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n");
    ref b.write("Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n");
    if opts.protocols.len > 0 { ref b.write("Sec-WebSocket-Protocol: {opts.protocols.join(", ")}\r\n"); }
    if !u.user.isEmpty() && !opts.headers.has("Authorization") {
        let colon = u.user.find(":");
        let name = colon == null ? u.user : u.user.sub(0, colon);
        let pass = colon == null ? "" : u.user.sub(colon + 1, u.user.len);
        ref b.write("Authorization: {http.basicAuth(http.urlDecode(name), http.urlDecode(pass))}\r\n");
    }
    for h in opts.headers.list { ref b.write("{h.name}: {h.value}\r\n"); }
    ref b.write("\r\n");
    await s.writeText(ref b.take())?;
    let (resp, keep) = await http.readResponse(s, false)?;
    if resp.status != 101 {
        s.close();
        return WsError.Handshake("the server answered {resp.status} {resp.reason}");
    }
    if !http.hasToken(resp.fields.get("upgrade"), "websocket") || (resp.fields.get("sec-websocket-accept") ?? "") != acceptKey(key) {
        s.close();
        return WsError.Handshake("bad Sec-WebSocket-Accept");
    }
    s.setTimeout(0.s);
    var sock = socketOf(s, true, opts.maxMessage);
    sock.protocol = resp.fields.get("sec-websocket-protocol") ?? "";
    sock
}

// acceptUpgrade answers a client's upgrade request on a server stream
// (http.Server does this for its websocket routes).
async fn acceptUpgrade(net.Stream s, str? key) : Socket ! WsError {
    if key == null || key.isEmpty() { return WsError.Handshake("no Sec-WebSocket-Key"); }
    await s.writeText("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {acceptKey(key)}\r\n\r\n")?;
    s.setTimeout(0.s);
    socketOf(s, false, 67108864)
}

impl Socket {
    // send sends a text message.
    async fn send(view self, str text) : void ! WsError unsafe {
        await self.frame(OP_TEXT, text.cstr(), text.len)
    }

    // sendBinary sends a binary message.
    async fn sendBinary(view self, view List<u8> data) : void ! WsError unsafe {
        await self.frame(OP_BINARY, mem.cast<u8>(data.asSlice().data()), data.len)
    }

    // ping sends a ping (the peer answers with a pong, which recv skips).
    async fn ping(view self, str payload = "") : void ! WsError unsafe {
        await self.frame(OP_PING, payload.cstr(), payload.len < 125 ? payload.len : 125)
    }

    // recv waits for the next message. A close frame from the peer is
    // answered and returned as WsError.Closed(code, reason).
    async fn recv(view self) : Message ! WsError unsafe {
        var msgOp = -1;
        var data = StrBuf.new();
        loop {
            let hdr = await self.s.readExact(2)?;
            let fin = (hdr[0] & 128) != 0;
            let op = int(hdr[0] & 15);
            let masked = (hdr[1] & 128) != 0;
            var n = int(hdr[1] & 127);
            if n == 126 {
                let ext = await self.s.readExact(2)?;
                n = (int(ext[0]) << 8) | int(ext[1]);
            } else if n == 127 {
                let ext = await self.s.readExact(8)?;
                n = 0;
                for i in 0..8 { n = (n << 8) | int(ext[i]); }
                if n < 0 { return WsError.Protocol("bad frame length"); }
            }
            if op >= 8 && (n > 125 || !fin) { return WsError.Protocol("bad control frame"); }
            if n > self.maxMessage || data.len() + n > self.maxMessage { return WsError.TooLarge; }
            var [4]u8 mask;
            if masked {
                let mk = await self.s.readExact(4)?;
                for i in 0..4 { mask[i] = mk[i]; }
            }
            var payload = n > 0 ? await self.s.readExactText(n)? : "";
            if masked && n > 0 {
                var pb = StrBuf.withCapacity(n);
                var i = 0;
                while i < n {
                    ref pb.writeByte(payload.byteAt(i) ^ mask[i & 3]);
                    i += 1;
                }
                payload = ref pb.take();
            }
            if op == OP_PING {
                await self.frame(OP_PONG, payload.cstr(), payload.len)?;
                continue;
            }
            if op == OP_PONG { continue; }
            if op == OP_CLOSE {
                var code = 1005;
                var reason = "";
                if payload.len >= 2 {
                    code = (int(payload.byteAt(0)) << 8) | int(payload.byteAt(1));
                    reason = payload.sub(2, payload.len);
                }
                // answer with the same code (unless this side started the
                // closing handshake), then end the connection
                if self.closing.swap(1) == 0 {
                    var [2]u8 cb;
                    cb[0] = u8.wrap(code >> 8);
                    cb[1] = u8.wrap(code);
                    let ignored = await self.frame(OP_CLOSE, mem.cast<u8>(mem.addr(cb)), code == 1005 ? 0 : 2);
                }
                self.s.close();
                return WsError.Closed(code, reason);
            }
            if op == OP_CONT {
                if msgOp < 0 { return WsError.Protocol("continuation without a message"); }
            } else if op == OP_TEXT || op == OP_BINARY {
                if msgOp >= 0 { return WsError.Protocol("new message inside a fragmented one"); }
                msgOp = op;
            } else {
                return WsError.Protocol("unknown opcode {op}");
            }
            ref data.write(payload);
            if fin {
                if msgOp == OP_TEXT { return Message.Text(ref data.take()); }
                let all = ref data.take();
                return Message.Binary(all.bytes());
            }
        }
    }

    // close sends a close frame, waits briefly for the peer's, and closes
    // the connection.
    async fn close(view self, int code = 1000, str reason = "") : void ! WsError unsafe {
        var b = StrBuf.new();
        ref b.writeByte(u8.wrap(code >> 8));
        ref b.writeByte(u8.wrap(code));
        ref b.write(reason.len > 123 ? reason.sub(0, 123) : reason);
        let body = ref b.take();
        if self.closing.swap(1) != 0 {
            self.s.close();
            return;
        }
        let sent = await self.frame(OP_CLOSE, body.cstr(), body.len);
        if sent.isOk() {
            self.s.setReadTimeout(2.s);
            loop {
                match await self.recv() {
                    Ok(m) => {},
                    Err(e) => { break; },
                }
            }
        }
        self.s.close();
    }

    // stream is the underlying connection.
    fn stream(view self) : net.Stream { self.s }

    fn isClosed(view self) : bool { self.s.isClosed() }

    // frame sends one frame with FIN set, masked when this is a client.
    priv async fn frame(view self, int op, *u8 p, int n) : void ! WsError unsafe {
        var b = StrBuf.withCapacity(n + 14);
        ref b.writeByte(u8.wrap(128 | op));
        let maskBit = self.client ? 128 : 0;
        if n < 126 {
            ref b.writeByte(u8.wrap(maskBit | n));
        } else if n < 65536 {
            ref b.writeByte(u8.wrap(maskBit | 126));
            ref b.writeByte(u8.wrap(n >> 8));
            ref b.writeByte(u8.wrap(n));
        } else {
            ref b.writeByte(u8.wrap(maskBit | 127));
            var sh = 56;
            while sh >= 0 {
                ref b.writeByte(u8.wrap(n >> sh));
                sh -= 8;
            }
        }
        if self.client {
            let r = nextRandom();
            var [4]u8 mask;
            for i in 0..4 {
                mask[i] = u8.wrap(r >> u64(i * 8));
                ref b.writeByte(mask[i]);
            }
            var i = 0;
            while i < n {
                ref b.writeByte(p[i] ^ mask[i & 3]);
                i += 1;
            }
        } else {
            ref b.writeBytes(p, n);
        }
        let frame = ref b.take();
        while !self.wlock.compareSwap(0, 1) { core.sleepRaw(100000); }
        let r = await self.s.writeText(frame);
        self.wlock.store(0);
        r?;
    }
}

// ---------------------------------------------------------------- base64, SHA-1

const B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

// base64Encode encodes bytes as standard base64 with padding.
fn base64Encode(view List<u8> data) : str {
    var b = StrBuf.withCapacity((data.len + 2) / 3 * 4);
    var i = 0;
    while i + 2 < data.len {
        let v = (int(data[i]) << 16) | (int(data[i + 1]) << 8) | int(data[i + 2]);
        ref b.writeByte(B64.byteAt((v >> 18) & 63));
        ref b.writeByte(B64.byteAt((v >> 12) & 63));
        ref b.writeByte(B64.byteAt((v >> 6) & 63));
        ref b.writeByte(B64.byteAt(v & 63));
        i += 3;
    }
    let left = data.len - i;
    if left == 1 {
        let v = int(data[i]) << 16;
        ref b.writeByte(B64.byteAt((v >> 18) & 63));
        ref b.writeByte(B64.byteAt((v >> 12) & 63));
        ref b.write("==");
    } else if left == 2 {
        let v = (int(data[i]) << 16) | (int(data[i + 1]) << 8);
        ref b.writeByte(B64.byteAt((v >> 18) & 63));
        ref b.writeByte(B64.byteAt((v >> 12) & 63));
        ref b.writeByte(B64.byteAt((v >> 6) & 63));
        ref b.writeByte(61);
    }
    ref b.take()
}

fn b64Val(u8 c) : int {
    if c >= 65 && c <= 90 { return int(c) - 65; }
    if c >= 97 && c <= 122 { return int(c) - 71; }
    if c >= 48 && c <= 57 { return int(c) + 4; }
    if c == 43 || c == 45 { return 62; }   // + (and - of the URL alphabet)
    if c == 47 || c == 95 { return 63; }   // / (and _)
    -1
}

// base64Decode decodes standard or URL-safe base64; padding is optional
// and whitespace is skipped.
fn base64Decode(str text) : List<u8> ! ParseError {
    var out = List<u8>();
    var acc = 0;
    var bits = 0;
    var i = 0;
    var ended = false;
    while i < text.len {
        let c = text.byteAt(i);
        i += 1;
        if c == 61 {
            ended = true;
            continue;
        }
        if c == 32 || c == 10 || c == 13 || c == 9 { continue; }
        let v = b64Val(c);
        if v < 0 || ended { return ParseError.Invalid(text); }
        acc = (acc << 6) | v;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            ref out.push(u8.wrap(acc >> bits));
            acc = acc & ((1 << bits) - 1);
        }
    }
    if bits >= 6 { return ParseError.Invalid(text); }
    out
}

fn rotl32(u32 x, u32 n) : u32 { (x << n) | (x >> (32 - n)) }

// sha1 is the SHA-1 digest of data (20 bytes). Not for security: the
// WebSocket handshake and checksums.
fn sha1(view List<u8> data) : List<u8> {
    var u32 h0 = 0x67452301;
    var u32 h1 = 0xEFCDAB89;
    var u32 h2 = 0x98BADCFE;
    var u32 h3 = 0x10325476;
    var u32 h4 = 0xC3D2E1F0;
    var msg = data.clone();
    let bitLen = u64.wrap(data.len) * 8;
    ref msg.push(128);
    while msg.len % 64 != 56 { ref msg.push(0); }
    var sh = 56;
    while sh >= 0 {
        ref msg.push(u8.wrap(bitLen >> u64(sh)));
        sh -= 8;
    }
    var [80]u32 w;
    var off = 0;
    while off < msg.len {
        for t in 0..16 {
            let j = off + t * 4;
            w[t] = (u32(msg[j]) << 24) | (u32(msg[j + 1]) << 16) | (u32(msg[j + 2]) << 8) | u32(msg[j + 3]);
        }
        for t in 16..80 { w[t] = rotl32(w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16], 1); }
        var a = h0;
        var b = h1;
        var c = h2;
        var d = h3;
        var e = h4;
        for t in 0..80 {
            var u32 f = 0;
            var u32 k = 0;
            if t < 20 {
                f = (b & c) | (~b & d);
                k = 0x5A827999;
            } else if t < 40 {
                f = b ^ c ^ d;
                k = 0x6ED9EBA1;
            } else if t < 60 {
                f = (b & c) | (b & d) | (c & d);
                k = 0x8F1BBCDC;
            } else {
                f = b ^ c ^ d;
                k = 0xCA62C1D6;
            }
            let tmp = rotl32(a, 5) + f + e + k + w[t];
            e = d;
            d = c;
            c = rotl32(b, 30);
            b = a;
            a = tmp;
        }
        h0 += a;
        h1 += b;
        h2 += c;
        h3 += d;
        h4 += e;
        off += 64;
    }
    var out = List<u8>.withCapacity(20);
    for h in [h0, h1, h2, h3, h4] {
        ref out.push(u8.wrap(h >> 24));
        ref out.push(u8.wrap(h >> 16));
        ref out.push(u8.wrap(h >> 8));
        ref out.push(u8.wrap(h));
    }
    out
}
