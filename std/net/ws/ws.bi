// ws: WebSocket (RFC 6455) clients and servers, over net streams, with
// optional permessage-deflate compression (RFC 7692).
//
//   let sock = await ws.connect("ws://localhost:8080/chat")?;   // wss:// for TLS
//   await sock.send("hello")?;
//   match await sock.recv()? {
//       Text(t) => print(t),
//       Binary(b) => print("{b.len} bytes"),
//   }
//   await sock.close()?;
//
// Servers accept sockets through http.Server.websocket(pattern, handler)
// (or websocketWith, with ServerOptions); connectOn runs a client's
// handshake over a stream the caller connected. Pings are answered with
// pongs (onPong sees the peer's pongs), fragmented messages joined, and a
// close frame from the peer is answered and ends recv with
// WsError.Closed(code, reason). The protocol's rules are
// checked as RFC 6455 asks: a server takes only masked frames and a client
// only unmasked ones, text must be UTF-8, control frames are short and
// whole, unknown opcodes and reserved bits are errors, and frames and
// messages over the size limits are refused. Each violation sends the
// matching close code (1002, 1007, 1009) and ends the connection. The
// handshake's SHA-1 and base64 come from std.crypto and
// std.encoding.base64, compression from std.io.compression.deflate.

import std.crypto;
import std.encoding.base64;
import std.io.compression.deflate;
import std.net;
import std.net.http;
import std.net.tls;
import std.rand;
import std.sync;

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
    int maxMessage = 67108864;          // larger messages fail with TooLarge (close 1009)
    int maxFrame = 16777216;            // larger frames fail with TooLarge (close 1009)
    int fragmentSize = 0;               // send messages longer than this as several frames; 0: one frame
    bool compress = false;              // offer permessage-deflate
    int compressLevel = 6;              // 1 (fast) to 9 (small)
    fn(str) onPong = ignorePong;        // called by recv with each pong's payload
}

fn ignorePong(str payload) {}

// ServerOptions for accepting sockets (http.Server.websocketWith).
struct ServerOptions {
    List<str> protocols = [];           // subprotocols this server speaks, preferred first
    int maxMessage = 67108864;
    int maxFrame = 16777216;
    int fragmentSize = 0;
    bool compress = false;              // accept permessage-deflate offers
    int compressLevel = 6;
    fn(str) onPong = ignorePong;        // called by recv with each pong's payload
}

const OP_CONT = 0;
const OP_TEXT = 1;
const OP_BINARY = 2;
const OP_CLOSE = 8;
const OP_PING = 9;
const OP_PONG = 10;
const ACCEPT_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const DEFLATE_EXT = "permessage-deflate; server_no_context_takeover; client_no_context_takeover";
// messages shorter than this go uncompressed even with permessage-deflate
const COMPRESS_MIN = 64;
// server frames longer than this are written without copying the payload
const COPY_MAX = 4096;

// Close codes (RFC 6455 7.4.1).
const CLOSE_NORMAL = 1000;
const CLOSE_GOING_AWAY = 1001;
const CLOSE_PROTOCOL = 1002;
const CLOSE_UNSUPPORTED = 1003;
const CLOSE_NO_STATUS = 1005;
const CLOSE_ABNORMAL = 1006;
const CLOSE_BAD_DATA = 1007;
const CLOSE_POLICY = 1008;
const CLOSE_TOO_BIG = 1009;
const CLOSE_EXTENSION = 1010;
const CLOSE_INTERNAL = 1011;

// SockState is what copies of a Socket share. The locks park the waiting
// task (a writer may wait long on a peer that does not read).
struct SockState {
    sync.Semaphore msgLock;   // one data message at a time (its frames stay together)
    sync.Semaphore frameLock; // one frame at a time (control frames go between fragments)
    sync.Semaphore readLock;  // one reader at a time: recv, or close reading the peer's answer
    Atomic<int> closing;      // set once this side has sent its close frame
    Atomic<int> lastPong;     // core.nowNanos when the last pong arrived, 0 before
    Atomic<int> peerCode;     // the code of the peer's close frame once it came, else 0
    Mutex<str> peerReason;    // and its reason
    Mutex<List<Message>> held; // messages close read while it waited, for recv
}

// Socket is an open WebSocket. Copies share it; one task may receive while
// others send.
struct Socket {
    priv net.Stream s;
    priv bool client;       // clients mask what they send; servers want masked frames
    priv SockState st;
    priv int maxMessage;
    priv int maxFrame;
    priv int fragmentSize;
    priv bool deflate;      // permessage-deflate is on
    priv int level;
    priv fn(str) onPong = ignorePong;
    str protocol = "";      // the subprotocol chosen in the handshake, if any
    str extensions = "";    // the Sec-WebSocket-Extensions agreed on, if any
}

fn stateNew() : SockState {
    SockState {
        msgLock: sync.Semaphore.new(1), frameLock: sync.Semaphore.new(1), readLock: sync.Semaphore.new(1),
        closing: Atomic<int>(0), lastPong: Atomic<int>(0), peerCode: Atomic<int>(0),
        peerReason: Mutex<str>.new(""), held: Mutex<List<Message>>.new(List<Message>()),
    }
}

fn socketOf(net.Stream s, bool client, int maxMessage) : Socket {
    Socket { s: s, client: client, st: stateNew(), maxMessage: maxMessage, maxFrame: maxMessage, fragmentSize: 0, deflate: false, level: 6 }
}

// acceptKey is Sec-WebSocket-Accept for a Sec-WebSocket-Key.
fn acceptKey(str key) : str { base64.encode(crypto.sha1("{key}{ACCEPT_GUID}".bytes())) }

// nextRandom is 64 random bits for masking keys and handshake keys: from
// the OS's secure generator (RFC 6455 10.3 wants keys an attacker cannot
// predict), or a seeded one if that fails.
fn nextRandom() : u64 unsafe {
    match crypto.randomU64() {
        Ok(v) => { return v; },
        Err(e) => {},
    }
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
    await clientHandshake(s, u, opts)
}

// connectOn runs a client's handshake for url over a stream the caller
// has connected (and set up TLS on, for wss) itself: a tunnel, a Unix
// socket, a proxy of its own. url gives the target and, unless
// opts.headers has one, the Host field. The stream is closed if the
// handshake fails.
async fn connectOn(net.Stream s, str url, Options opts = {}) : Socket ! WsError {
    let u = match http.parseUrl(url) {
        Ok(x) => x,
        Err(e) => {
            s.close();
            return e;
        },
    };
    await clientHandshake(s, u, opts)
}

// clientHandshake sends the upgrade request on s and checks the answer.
async fn clientHandshake(net.Stream s, http.Url u, view Options opts) : Socket ! WsError {
    s.setTimeout(opts.timeout);
    var keyBytes = List<u8>();
    let r1 = nextRandom();
    let r2 = nextRandom();
    for i in 0..8 { ref keyBytes.push(u8.wrap(r1 >> u64(i * 8))); }
    for i in 0..8 { ref keyBytes.push(u8.wrap(r2 >> u64(i * 8))); }
    let key = base64.encode(keyBytes);
    var b = StrBuf.new();
    let target = u.target();
    ref b.write("GET {target.isEmpty() ? "/" : target} HTTP/1.1\r\n");
    if !opts.headers.has("Host") { ref b.write("Host: {u.authority()}\r\n"); }
    ref b.write("Upgrade: websocket\r\nConnection: Upgrade\r\n");
    ref b.write("Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n");
    if opts.protocols.len > 0 { ref b.write("Sec-WebSocket-Protocol: {opts.protocols.join(", ")}\r\n"); }
    if opts.compress { ref b.write("Sec-WebSocket-Extensions: {DEFLATE_EXT}\r\n"); }
    if !u.user.isEmpty() && !opts.headers.has("Authorization") {
        let colon = u.user.find(":");
        let name = colon == null ? u.user : u.user.sub(0, colon);
        let pass = colon == null ? "" : u.user.sub(colon + 1, u.user.len);
        ref b.write("Authorization: {http.basicAuth(http.urlDecode(name), http.urlDecode(pass))}\r\n");
    }
    for h in opts.headers.list { ref b.write("{h.name}: {h.value}\r\n"); }
    ref b.write("\r\n");
    match await s.writeText(ref b.take()) {
        Ok(v) => {},
        Err(e) => {
            s.close();
            return e;
        },
    }
    let (resp, keep) = match await http.readResponse(s, false) {
        Ok(x) => x,
        Err(e) => {
            s.close();
            return e;
        },
    };
    if resp.status != 101 {
        s.close();
        return WsError.Handshake("the server answered {resp.status} {resp.reason}");
    }
    if !http.hasToken(resp.fields.get("upgrade"), "websocket") || (resp.fields.get("sec-websocket-accept") ?? "") != acceptKey(key) {
        s.close();
        return WsError.Handshake("bad Sec-WebSocket-Accept");
    }
    let proto = resp.fields.get("sec-websocket-protocol") ?? "";
    if !proto.isEmpty() && !opts.protocols.contains(proto) {
        s.close();
        return WsError.Handshake("the server chose subprotocol {proto}, which was not offered");
    }
    // an extension the client did not offer, or permessage-deflate with
    // parameters it cannot honour, fails the connection (RFC 6455 4.1)
    let ext = (resp.fields.get("sec-websocket-extensions") ?? "").trim();
    if !ext.isEmpty() && (!opts.compress || !deflateAnswerOk(ext)) {
        s.close();
        return WsError.Handshake("the server answered with extensions that were not offered: {ext}");
    }
    s.setTimeout(0.s);
    var sock = socketOf(s, true, opts.maxMessage);
    sock.maxFrame = opts.maxFrame;
    sock.fragmentSize = opts.fragmentSize;
    sock.deflate = !ext.isEmpty();
    sock.level = opts.compressLevel;
    sock.onPong = opts.onPong;
    sock.protocol = proto;
    sock.extensions = ext;
    sock
}

// ExtParam is one parameter of an extension offer: name and value ("" if none).
struct ExtParam {
    str name;
    str value;
}

// Extension is one offer in a Sec-WebSocket-Extensions value.
struct Extension {
    str name;
    List<ExtParam> params;
}

// parseExtensions splits a Sec-WebSocket-Extensions value into offers.
fn parseExtensions(str value) : List<Extension> {
    var out = List<Extension>();
    for offer in value.split(",") {
        let parts = offer.split(";");
        let name = parts[0].trim().toLower();
        if name.isEmpty() { continue; }
        var ps = List<ExtParam>();
        for k in 1..parts.len {
            let p = parts[k].trim();
            if p.isEmpty() { continue; }
            let eq = p.find("=");
            if eq == null {
                ref ps.push(ExtParam { name: p.toLower(), value: "" });
            } else {
                var v = p.sub(eq + 1, p.len).trim();
                if v.len >= 2 && v.startsWith("\"") && v.endsWith("\"") { v = v.sub(1, v.len - 1); }
                ref ps.push(ExtParam { name: p.sub(0, eq).trim().toLower(), value: v });
            }
        }
        ref out.push(Extension { name: name, params: ps });
    }
    out
}

// deflateAnswerOk checks a server's answer to this client's offer: one
// permessage-deflate without context takeover on the server's side, and
// nothing this side would have to honour.
fn deflateAnswerOk(str value) : bool {
    let offers = parseExtensions(value);
    if offers.len != 1 || offers[0].name != "permessage-deflate" { return false; }
    var serverNoTakeover = false;
    for p in offers[0].params {
        if p.name == "server_no_context_takeover" {
            serverNoTakeover = true;
        } else if p.name == "server_max_window_bits" {
            let bits = p.value.parseInt().or(0);
            if bits < 8 || bits > 15 { return false; }
        } else if p.name != "client_no_context_takeover" {
            return false;
        }
    }
    serverNoTakeover
}

// deflateOfferOk reports whether this server can take a client's
// permessage-deflate offer. It answers with DEFLATE_EXT (no context
// takeover either way, so each message is compressed on its own), which
// it cannot do when the client wants a window under 32 KiB for what the
// server sends.
fn deflateOfferOk(view List<ExtParam> ps) : bool {
    for p in ps {
        if p.name == "server_max_window_bits" {
            if p.value.parseInt().or(0) != 15 { return false; }
        } else if p.name != "client_no_context_takeover" && p.name != "server_no_context_takeover" && p.name != "client_max_window_bits" {
            return false;
        }
    }
    true
}

// Handshake is a server's answer to an upgrade request: see negotiate.
struct Handshake {
    str accept;             // Sec-WebSocket-Accept
    str protocol = "";      // the chosen subprotocol, "" for none
    str extensions = "";    // the Sec-WebSocket-Extensions answer, "" for none
    bool deflate = false;
}

// negotiate checks a client's upgrade request (GET, Upgrade: websocket,
// Sec-WebSocket-Version 13, a 16-byte key) and picks the subprotocol (the
// first of opts.protocols the client offered) and extensions.
// http.Server's websocket routes use it; a handler can too, with
// http.Response.upgrade and accept.
fn negotiate(view http.Request req, view ServerOptions opts) : Handshake ! WsError {
    if req.method != "GET" { return WsError.Handshake("a WebSocket upgrade must be a GET"); }
    if !http.hasToken(req.headers.get("upgrade"), "websocket") || !http.hasToken(req.headers.get("connection"), "upgrade") {
        return WsError.Handshake("not a WebSocket upgrade");
    }
    if (req.headers.get("sec-websocket-version") ?? "").trim() != "13" { return WsError.Handshake("unsupported Sec-WebSocket-Version"); }
    let key = (req.headers.get("sec-websocket-key") ?? "").trim();
    let raw = base64.decode(key).or(List<u8>());
    if raw.len != 16 { return WsError.Handshake("bad Sec-WebSocket-Key"); }
    var h = Handshake { accept: acceptKey(key) };
    var offered = List<str>();
    for v in req.headers.values("sec-websocket-protocol") {
        for t in v.split(",") { ref offered.push(t.trim()); }
    }
    for p in opts.protocols {
        if offered.contains(p) {
            h.protocol = p;
            break;
        }
    }
    if opts.compress {
        for v in req.headers.values("sec-websocket-extensions") {
            for o in parseExtensions(v) {
                if !h.deflate && o.name == "permessage-deflate" && deflateOfferOk(o.params) {
                    h.deflate = true;
                    h.extensions = DEFLATE_EXT;
                }
            }
        }
    }
    h
}

// accept makes a server Socket on a stream whose 101 answer (with the
// Handshake's headers) has been sent.
fn accept(net.Stream s, view Handshake h, view ServerOptions opts) : Socket {
    s.setTimeout(0.s);
    var sock = socketOf(s, false, opts.maxMessage);
    sock.maxFrame = opts.maxFrame;
    sock.fragmentSize = opts.fragmentSize;
    sock.deflate = h.deflate;
    sock.level = opts.compressLevel;
    sock.onPong = opts.onPong;
    sock.protocol = h.protocol;
    sock.extensions = h.extensions;
    sock
}

// acceptUpgrade answers a client's upgrade request on a server stream
// with no subprotocol or extensions (http.Server's websocket routes use
// negotiate and accept).
async fn acceptUpgrade(net.Stream s, str? key) : Socket ! WsError {
    if key == null || key.isEmpty() { return WsError.Handshake("no Sec-WebSocket-Key"); }
    await s.writeText("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {acceptKey(key)}\r\n\r\n")?;
    s.setTimeout(0.s);
    socketOf(s, false, 67108864)
}

// ---------------------------------------------------------------- UTF-8

// validUtf8 checks that n bytes at p are well-formed UTF-8 (no overlong
// forms, surrogates or code points past U+10FFFF), eight ASCII bytes at a
// time where it can.
fn validUtf8(*u8 p, int n) : bool unsafe {
    var i = 0;
    while i < n {
        if i + 8 <= n && (mem.cast<u64>(mem.offset(p, i))[0] & 0x8080808080808080) == 0 {
            i += 8;
            continue;
        }
        let c = p[i];
        if c < 0x80 {
            i += 1;
            continue;
        }
        if c < 0xC2 || c > 0xF4 { return false; }
        if c < 0xE0 {
            if i + 1 >= n || (p[i + 1] & 0xC0) != 0x80 { return false; }
            i += 2;
            continue;
        }
        if c < 0xF0 {
            if i + 2 >= n { return false; }
            let c1 = p[i + 1];
            if (c1 & 0xC0) != 0x80 || (p[i + 2] & 0xC0) != 0x80 { return false; }
            if c == 0xE0 && c1 < 0xA0 { return false; }      // overlong
            if c == 0xED && c1 >= 0xA0 { return false; }     // surrogates
            i += 3;
            continue;
        }
        if i + 3 >= n { return false; }
        let c1 = p[i + 1];
        if (c1 & 0xC0) != 0x80 || (p[i + 2] & 0xC0) != 0x80 || (p[i + 3] & 0xC0) != 0x80 { return false; }
        if c == 0xF0 && c1 < 0x90 { return false; }          // overlong
        if c == 0xF4 && c1 >= 0x90 { return false; }         // past U+10FFFF
        i += 4;
    }
    true
}

// utf8Prefix reports whether n bytes at p could start well-formed UTF-8:
// valid, but for a sequence cut off at the end that could still be
// completed. Fragments of a text message are checked with it as they
// arrive, so bad text fails at once.
fn utf8Prefix(*u8 p, int n) : bool unsafe {
    // find where the last sequence starts (at most 3 bytes back)
    var k = n;
    var back = 0;
    while k > 0 && back < 3 && (p[k - 1] & 0xC0) == 0x80 {
        k -= 1;
        back += 1;
    }
    if k == 0 || p[k - 1] < 0xC0 { return validUtf8(p, n); }
    let at = k - 1;
    let lead = p[at];
    let need = lead >= 0xF0 ? 4 : (lead >= 0xE0 ? 3 : 2);
    if n - at >= need { return validUtf8(p, n); }
    // a cut sequence: its lead and second byte must allow a completion
    if lead < 0xC2 || lead > 0xF4 { return false; }
    if n - at >= 2 {
        let c1 = p[at + 1];
        if lead == 0xE0 && c1 < 0xA0 { return false; }
        if lead == 0xED && c1 >= 0xA0 { return false; }
        if lead == 0xF0 && c1 < 0x90 { return false; }
        if lead == 0xF4 && c1 >= 0x90 { return false; }
    }
    validUtf8(p, at)
}

// maskBytes XORs n bytes at p with the 4-byte key (as a u32 in memory
// order), eight bytes at a time.
fn maskBytes(*u8 p, int n, u32 key) unsafe {
    let k64 = u64(key) | (u64(key) << 32);
    var i = 0;
    while i + 8 <= n {
        let q = mem.cast<u64>(mem.offset(p, i));
        q[0] = q[0] ^ k64;
        i += 8;
    }
    while i < n {
        p[i] = p[i] ^ u8.wrap(key >> u32((i & 3) * 8));
        i += 1;
    }
}

// validCloseCode reports whether a close frame may carry code (RFC 6455
// 7.4: 1004-1006 and 1015 are never sent, 1016-2999 are reserved).
fn validCloseCode(int code) : bool {
    if code >= 3000 && code <= 4999 { return true; }
    code >= 1000 && code <= 1014 && code != 1004 && code != 1005 && code != 1006
}

// lock takes a socket lock; NetError.Cancelled if the task is cancelled
// while it waits.
fn lock(view sync.Semaphore s) : void ! WsError {
    if !s.acquire() { return WsError.NetError(net.NetError.Cancelled); }
}

// ---------------------------------------------------------------- frames

impl Socket {
    // send sends a text message.
    async fn send(view self, str text) : void ! WsError unsafe {
        await self.message(OP_TEXT, text.cstr(), text.len, self.fragmentSize)
    }

    // sendBinary sends a binary message.
    async fn sendBinary(view self, view List<u8> data) : void ! WsError unsafe {
        await self.message(OP_BINARY, data.asSlice().data(), data.len, self.fragmentSize)
    }

    // sendFragmented sends a text message as frames of at most frameSize bytes.
    async fn sendFragmented(view self, str text, int frameSize) : void ! WsError unsafe {
        await self.message(OP_TEXT, text.cstr(), text.len, frameSize)
    }

    // sendBinaryFragmented sends a binary message as frames of at most
    // frameSize bytes.
    async fn sendBinaryFragmented(view self, view List<u8> data, int frameSize) : void ! WsError unsafe {
        await self.message(OP_BINARY, data.asSlice().data(), data.len, frameSize)
    }

    // ping sends a ping; the peer answers with a pong, which recv skips
    // (lastPong says when one came, and opts.onPong sees it).
    async fn ping(view self, str payload = "") : void ! WsError unsafe {
        await self.frame(OP_PING, payload.cstr(), payload.len < 125 ? payload.len : 125, true, false)
    }

    // pong sends an unsolicited pong, a one-way heartbeat.
    async fn pong(view self, str payload = "") : void ! WsError unsafe {
        await self.frame(OP_PONG, payload.cstr(), payload.len < 125 ? payload.len : 125, true, false)
    }

    // lastPong is when the last pong arrived (core.nowNanos), 0 before one.
    fn lastPong(view self) : int { self.st.lastPong.load() }

    // isCompressed reports whether permessage-deflate is on.
    fn isCompressed(view self) : bool { self.deflate }

    // recv waits for the next message. A close frame from the peer is
    // answered and returned as WsError.Closed(code, reason); a frame that
    // breaks the protocol closes the connection with 1002 (1007 for bad
    // UTF-8, 1009 for a frame or message too large) and returns
    // WsError.Protocol (WsError.TooLarge).
    // One recv runs at a time (others wait for it), and close leaves the
    // peer's answer to a running one.
    async fn recv(view self) : Message ! WsError {
        lock(self.st.readLock)?;
        defer self.st.readLock.release();
        // what close read while it waited for the peer's answer
        var List<Message> got = [];
        self.st.held.lock((ref List<Message> l) => {
            if l.len > 0 { ref got.push(ref l.remove(0)); }
        });
        if got.len > 0 { return got[0]; }
        let code = self.st.peerCode.load();
        if code != 0 { return WsError.Closed(code, self.st.peerReason.get()); }
        await self.recvInner()
    }

    priv async fn recvInner(view self) : Message ! WsError unsafe {
        var msgOp = -1;
        var compressed = false;
        var data = StrBuf.new();
        loop {
            let hdr = await self.s.readExact(2)?;
            let b0 = int(hdr[0]);
            let b1 = int(hdr[1]);
            let fin = (b0 & 128) != 0;
            let rsv1 = (b0 & 64) != 0;
            let op = b0 & 15;
            let masked = (b1 & 128) != 0;
            var n = b1 & 127;
            if n == 126 {
                let ext = await self.s.readExact(2)?;
                n = (int(ext[0]) << 8) | int(ext[1]);
            } else if n == 127 {
                let ext = await self.s.readExact(8)?;
                if (ext[0] & 128) != 0 { return await self.fail(CLOSE_PROTOCOL, "bad frame length"); }
                n = 0;
                for i in 0..8 { n = (n << 8) | int(ext[i]); }
            }
            if (b0 & 48) != 0 { return await self.fail(CLOSE_PROTOCOL, "reserved bits set"); }
            if op >= 8 {
                if op > OP_PONG { return await self.fail(CLOSE_PROTOCOL, "unknown opcode {op}"); }
                if n > 125 || !fin { return await self.fail(CLOSE_PROTOCOL, "bad control frame"); }
                if rsv1 { return await self.fail(CLOSE_PROTOCOL, "compressed control frame"); }
            } else if op > OP_BINARY {
                return await self.fail(CLOSE_PROTOCOL, "unknown opcode {op}");
            }
            if !self.client && !masked { return await self.fail(CLOSE_PROTOCOL, "unmasked frame from a client"); }
            if self.client && masked { return await self.fail(CLOSE_PROTOCOL, "masked frame from a server"); }
            if n > self.maxFrame { return await self.fail(CLOSE_TOO_BIG, "frame too large"); }
            var u32 key = 0;
            if masked {
                let mk = await self.s.readExact(4)?;
                key = mem.cast<u32>(mk.asSlice().data())[0];
            }
            let payload = n > 0 ? await self.s.readExact(n)? : List<u8>();
            let pp = payload.asSlice().data();
            if masked && n > 0 { maskBytes(pp, n, key); }
            if op == OP_PING {
                await self.frame(OP_PONG, pp, n, true, false)?;
                continue;
            }
            if op == OP_PONG {
                self.st.lastPong.store(core.nowNanos());
                self.onPong(core.strFromBytes(pp, n));
                continue;
            }
            if op == OP_CLOSE {
                var code = CLOSE_NO_STATUS;
                var reason = "";
                if n == 1 { return await self.fail(CLOSE_PROTOCOL, "one-byte close payload"); }
                if n >= 2 {
                    code = (int(payload[0]) << 8) | int(payload[1]);
                    if !validCloseCode(code) { return await self.fail(CLOSE_PROTOCOL, "bad close code {code}"); }
                    if !validUtf8(mem.offset(pp, 2), n - 2) { return await self.fail(CLOSE_BAD_DATA, "close reason is not UTF-8"); }
                    reason = core.strFromBytes(mem.offset(pp, 2), n - 2);
                }
                self.st.peerReason.set(reason);
                self.st.peerCode.store(code);
                // answer with the same code (unless this side started the
                // closing handshake), then end the connection
                if self.st.closing.swap(1) == 0 {
                    var [2]u8 cb;
                    cb[0] = u8.wrap(code >> 8);
                    cb[1] = u8.wrap(code);
                    let ignored = await self.frame(OP_CLOSE, mem.cast<u8>(mem.addr(cb)), code == CLOSE_NO_STATUS ? 0 : 2, true, false);
                }
                self.s.close();
                return WsError.Closed(code, reason);
            }
            if op == OP_CONT {
                if msgOp < 0 { return await self.fail(CLOSE_PROTOCOL, "continuation without a message"); }
                if rsv1 { return await self.fail(CLOSE_PROTOCOL, "RSV1 on a continuation frame"); }
            } else {
                if msgOp >= 0 { return await self.fail(CLOSE_PROTOCOL, "new message inside a fragmented one"); }
                if rsv1 && !self.deflate { return await self.fail(CLOSE_PROTOCOL, "reserved bits set"); }
                msgOp = op;
                compressed = rsv1;
            }
            if data.len() + n > self.maxMessage { return await self.fail(CLOSE_TOO_BIG, "message too large"); }
            ref data.writeBytes(pp, n);
            // fail bad text as soon as a fragment shows it
            if msgOp == OP_TEXT && !compressed && !fin && !utf8Prefix(data.rawData(), data.len()) {
                return await self.fail(CLOSE_BAD_DATA, "text is not UTF-8");
            }
            if !fin { continue; }
            var all = ref data.take();
            if compressed {
                match self.inflate(all) {
                    Ok(t) => { all = t; },
                    Err(e) => match e {
                        TooLarge => { return await self.fail(CLOSE_TOO_BIG, "message too large"); },
                        _ => { return await self.fail(CLOSE_BAD_DATA, "bad compressed data"); },
                    },
                }
            }
            if msgOp == OP_TEXT {
                if !validUtf8(all.cstr(), all.len) { return await self.fail(CLOSE_BAD_DATA, "text is not UTF-8"); }
                return Message.Text(all);
            }
            return Message.Binary(all.bytes());
        }
    }

    // inflate decompresses a permessage-deflate message (RFC 7692 7.2.2):
    // the payload, then the 00 00 ff ff of the empty stored block the
    // sender left off. A sender may end with a final block instead (7.2.3.4),
    // after which what is left of that empty block is ignored: the last
    // bytes go in one at a time so the end is seen where it is.
    priv fn inflate(view self, view str data) : str ! WsError unsafe {
        var inf = deflate.Inflater.new(deflate.Format.Raw);
        var out = StrBuf.new();
        let n = data.len;
        let head = n > 4 ? n - 4 : 0;
        var at = 0;
        while at < n + 4 && !inf.done() {
            var piece = List<u8>();
            if at < head {
                net.appendBytes(ref piece, data.cstr(), head);
                at = head;
            } else if at < n {
                ref piece.push(data.byteAt(at));
                at += 1;
            } else {
                let List<u8> tail = [0, 0, 255, 255];
                piece = tail;
                at = n + 4;
            }
            let got = match ref inf.write(piece) {
                Ok(x) => x,
                Err(e) => { return WsError.Protocol("bad compressed data"); },
            };
            ref out.writeBytes(got.asSlice().data(), got.len);
            if out.len() > self.maxMessage { return WsError.TooLarge; }
        }
        ref out.take()
    }

    // fail ends the connection after a protocol error: a close frame with
    // code, unless one went out already, then the stream closed.
    priv async fn fail(view self, int code, str why) : Message ! WsError unsafe {
        if self.st.closing.swap(1) == 0 {
            var [2]u8 cb;
            cb[0] = u8.wrap(code >> 8);
            cb[1] = u8.wrap(code);
            let ignored = await self.frame(OP_CLOSE, mem.cast<u8>(mem.addr(cb)), 2, true, false);
        }
        self.s.close();
        if code == CLOSE_TOO_BIG { return WsError.TooLarge; }
        WsError.Protocol(why)
    }

    // close starts the closing handshake: it sends a close frame and waits
    // up to 2 s for the peer's close frame, then closes the connection.
    // A recv running on another task sees the answer (and returns
    // WsError.Closed); without one, close reads it itself, keeping the
    // messages that come before it for the next recv.
    async fn close(view self, int code = 1000, str reason = "") : void ! WsError unsafe {
        // the reason is cut to fit a control frame, at a UTF-8 boundary
        var r = reason;
        if r.len > 123 {
            var k = 123;
            while k > 0 && (r.byteAt(k) & 0xC0) == 0x80 { k -= 1; }
            r = r.sub(0, k);
        }
        var b = StrBuf.new();
        ref b.writeByte(u8.wrap(code >> 8));
        ref b.writeByte(u8.wrap(code));
        ref b.write(r);
        let body = ref b.take();
        if self.st.closing.swap(1) != 0 {
            self.s.close();
            return;
        }
        let sent = await self.frame(OP_CLOSE, body.cstr(), body.len, true, false);
        let deadline = core.nowNanos() + 2000000000;
        if sent.isOk() && self.st.readLock.acquireTimeout(1, 2.s) {
            let left = deadline - core.nowNanos();
            if self.st.peerCode.load() == 0 && !self.s.isClosed() && left > 0 {
                self.s.setReadTimeout(Duration { nanos: left });
                loop {
                    match await self.recvInner() {
                        Ok(m) => self.st.held.lock((ref List<Message> l) => { ref l.push(m); }),
                        Err(e) => { break; },
                    }
                }
            }
            self.st.readLock.release();
        }
        self.s.close();
    }

    // stream is the underlying connection.
    fn stream(view self) : net.Stream { self.s }

    fn isClosed(view self) : bool { self.s.isClosed() }

    // message sends a data message: compressed when permessage-deflate is
    // on and it is long enough to gain, in frames of at most fragment
    // bytes (0: one frame).
    priv async fn message(view self, int op, *u8 p, int n, int fragment) : void ! WsError unsafe {
        var src = p;
        var len = n;
        var rsv1 = false;
        var packed = List<u8>();
        if self.deflate && n >= COMPRESS_MIN {
            var raw = List<u8>.fromRaw(p, n, n);    // borrowed: forgotten below
            packed = deflate.compress(raw, self.level, deflate.Format.Raw);
            mem.forget(mem.take(raw));
            src = packed.asSlice().data();
            len = packed.len;
            rsv1 = true;
        }
        lock(self.st.msgLock)?;
        defer self.st.msgLock.release();
        if fragment <= 0 || len <= fragment {
            return await self.frame(op, src, len, true, rsv1);
        }
        var off = 0;
        while off < len {
            let k = len - off < fragment ? len - off : fragment;
            let first = off == 0;
            await self.frame(first ? op : OP_CONT, mem.offset(src, off), k, off + k == len, first && rsv1)?;
            off += k;
        }
    }

    // frame sends one frame, masked when this is a client. A server's long
    // payload goes out as it is, after the header.
    priv async fn frame(view self, int op, *u8 p, int n, bool fin, bool rsv1) : void ! WsError unsafe {
        let direct = !self.client && n > COPY_MAX;
        var b = StrBuf.withCapacity(direct ? 14 : n + 14);
        ref b.writeByte(u8.wrap((fin ? 128 : 0) | (rsv1 ? 64 : 0) | op));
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
            let key = u32.wrap(nextRandom());
            var [1]u32 kb;
            kb[0] = key;
            ref b.writeBytes(mem.cast<u8>(mem.addr(kb)), 4);
            let at = b.len();
            ref b.writeBytes(p, n);
            maskBytes(mem.offset(b.rawData(), at), n, key);
        } else if !direct {
            ref b.writeBytes(p, n);
        }
        let head = ref b.take();
        lock(self.st.frameLock)?;
        var r = await self.s.writeText(head);
        if r.isOk() && direct { r = await self.s.writeRaw(p, n); }
        self.st.frameLock.release();
        r?;
    }
}
