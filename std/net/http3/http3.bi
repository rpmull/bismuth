// http3: HTTP/3 (RFC 9114) on std.net.quic, with QPACK (RFC 9204), and
// WebTransport over HTTP/3 (draft-ietf-webtrans-http3 as browsers speak
// it: SETTINGS_ENABLE_WEBTRANSPORT, HTTP datagrams, extended CONNECT with
// :protocol webtransport), replacing h3 and wtransport.
//
//   let c = await http3.connect("example.com:443")?;
//   let r = await c.send({ url: "https://example.com/" })?;
//   print("{r.status} {r.body.len}");
//
//   var srv = http3.Server.new(handler);              // fn(ref http3.ServerRequest), streaming
//   var srv = http3.Server.routes(app);               // an http.Server's routes, buffered
//   ref srv.webtransport("/live", sessionHandler);    // fn(http3.Session)
//   await srv.listen(":443", { tls: cfg })?;          // cfg's ALPN must offer "h3"
//
// Requests and responses stream: a client's Exchange writes the request
// body and reads the response's as it comes, a server's handler reads
// the request body and writes the response the same way. Not supported:
// server push (never enabled: no MAX_PUSH_ID is sent), the dynamic table
// when encoding (decoding has it, up to Options.qpackTableCapacity),
// blocked streams, priorities (RFC 9218: the header passes through).

import std.net;
import std.net.tls;
import std.net.quic;
import std.net.http;
import std.crypto.x509;

// H3Error is what HTTP/3 calls fail with.
enum H3Error {
    from quic.QuicError,               // the connection, or a stream of it
    Protocol(int code, str reason),    // the peer broke HTTP/3 (the connection is closed with code)
    Message(str reason),               // a malformed request or response
    Rejected(int code),                // the peer reset the request (H3_REQUEST_REJECTED, ...)
    GoAway,                            // the server is going away: no new requests on this connection
    NotFound,                          // no WebTransport endpoint at the path (or the server has none)
    Refused(int status),               // the server refused a WebTransport session with this status
    BadUrl(str url),
    Unsupported(str what),
}

impl H3Error {
    fn message(view self) : str {
        match self {
            QuicError(e) => e.message(),
            Protocol(c, r) => "{errorName(c)}{r == "" ? "" : ": {r}"}",
            Message(r) => "malformed message: {r}",
            Rejected(c) => "the peer reset the request: {errorName(c)}",
            GoAway => "the server is going away",
            NotFound => "no WebTransport endpoint there",
            Refused(s) => "WebTransport refused with status {s}",
            BadUrl(u) => "bad url {u}",
            Unsupported(w) => "not supported: {w}",
        }
    }
}

// HTTP/3 error codes (RFC 9114 8.1).
const H3_NO_ERROR = 0x100;
const H3_GENERAL_PROTOCOL_ERROR = 0x101;
const H3_INTERNAL_ERROR = 0x102;
const H3_STREAM_CREATION_ERROR = 0x103;
const H3_CLOSED_CRITICAL_STREAM = 0x104;
const H3_FRAME_UNEXPECTED = 0x105;
const H3_FRAME_ERROR = 0x106;
const H3_EXCESSIVE_LOAD = 0x107;
const H3_ID_ERROR = 0x108;
const H3_SETTINGS_ERROR = 0x109;
const H3_MISSING_SETTINGS = 0x10a;
const H3_REQUEST_REJECTED = 0x10b;
const H3_REQUEST_CANCELLED = 0x10c;
const H3_REQUEST_INCOMPLETE = 0x10d;
const H3_MESSAGE_ERROR = 0x10e;
const H3_CONNECT_ERROR = 0x10f;
const H3_VERSION_FALLBACK = 0x110;

fn errorName(int code) : str {
    match code {
        0x100 => "H3_NO_ERROR",
        0x101 => "H3_GENERAL_PROTOCOL_ERROR",
        0x102 => "H3_INTERNAL_ERROR",
        0x103 => "H3_STREAM_CREATION_ERROR",
        0x104 => "H3_CLOSED_CRITICAL_STREAM",
        0x105 => "H3_FRAME_UNEXPECTED",
        0x106 => "H3_FRAME_ERROR",
        0x107 => "H3_EXCESSIVE_LOAD",
        0x108 => "H3_ID_ERROR",
        0x109 => "H3_SETTINGS_ERROR",
        0x10a => "H3_MISSING_SETTINGS",
        0x10b => "H3_REQUEST_REJECTED",
        0x10c => "H3_REQUEST_CANCELLED",
        0x10d => "H3_REQUEST_INCOMPLETE",
        0x10e => "H3_MESSAGE_ERROR",
        0x10f => "H3_CONNECT_ERROR",
        0x110 => "H3_VERSION_FALLBACK",
        0x200 => "QPACK_DECOMPRESSION_FAILED",
        0x201 => "QPACK_ENCODER_STREAM_ERROR",
        0x202 => "QPACK_DECODER_STREAM_ERROR",
        _ => "error 0x{code:x}",
    }
}

// Frame types (RFC 9114 7.2).
const FRAME_DATA = 0x0;
const FRAME_HEADERS = 0x1;
const FRAME_CANCEL_PUSH = 0x3;
const FRAME_SETTINGS = 0x4;
const FRAME_PUSH_PROMISE = 0x5;
const FRAME_GOAWAY = 0x7;
const FRAME_MAX_PUSH_ID = 0xd;

// Unidirectional stream types.
const STREAM_CONTROL = 0x00;
const STREAM_PUSH = 0x01;
const STREAM_QPACK_ENCODER = 0x02;
const STREAM_QPACK_DECODER = 0x03;
const STREAM_WEBTRANSPORT = 0x54;
// The first bytes of a WebTransport bidirectional stream.
const WT_BIDI_SIGNAL = 0x41;

// Settings (RFC 9114 7.2.4, RFC 9204, RFC 9220, RFC 9297, WebTransport).
const SETTING_QPACK_MAX_TABLE_CAPACITY = 0x01;
const SETTING_MAX_FIELD_SECTION_SIZE = 0x06;
const SETTING_QPACK_BLOCKED_STREAMS = 0x07;
const SETTING_ENABLE_CONNECT_PROTOCOL = 0x08;
const SETTING_H3_DATAGRAM = 0x33;
const SETTING_H3_DATAGRAM_DRAFT = 0xffd277;
const SETTING_ENABLE_WEBTRANSPORT = 0x2b603742;
const SETTING_WEBTRANSPORT_MAX_SESSIONS = 0xc671706a;

// Settings are what the peer declared.
struct Settings {
    int qpackTableCapacity = 0;
    int maxFieldSectionSize = -1;       // -1: no limit
    int qpackBlockedStreams = 0;
    bool connectProtocol = false;
    bool datagram = false;
    bool webtransport = false;
}

// Options are this side's HTTP/3 settings.
struct Options {
    int qpackTableCapacity = 0;         // dynamic table the peer's encoder may use (0: none)
    int maxFieldSectionSize = 65536;    // the largest header block accepted
    bool webtransport = false;          // offer WebTransport, extended CONNECT and HTTP datagrams
    int maxBodyBytes = 16777216;        // buffered bodies (send, routed handlers) larger than this fail
}

fn encodeSettings(view Options o) : List<u8> {
    var b = tls.Buf.new();
    quic.putVarint(ref b, SETTING_QPACK_MAX_TABLE_CAPACITY);
    quic.putVarint(ref b, o.qpackTableCapacity);
    quic.putVarint(ref b, SETTING_QPACK_BLOCKED_STREAMS);
    quic.putVarint(ref b, 0);
    quic.putVarint(ref b, SETTING_MAX_FIELD_SECTION_SIZE);
    quic.putVarint(ref b, o.maxFieldSectionSize);
    if o.webtransport {
        for id in [SETTING_ENABLE_CONNECT_PROTOCOL, SETTING_H3_DATAGRAM, SETTING_H3_DATAGRAM_DRAFT, SETTING_ENABLE_WEBTRANSPORT] {
            quic.putVarint(ref b, id);
            quic.putVarint(ref b, 1);
        }
        quic.putVarint(ref b, SETTING_WEBTRANSPORT_MAX_SESSIONS);
        quic.putVarint(ref b, 16);
    }
    // a reserved setting, so peers keep ignoring unknown ones (RFC 9114 7.2.4.1)
    quic.putVarint(ref b, 0x1f * 7 + 0x21);
    quic.putVarint(ref b, 0);
    b.toList()
}

fn parseSettings(view List<u8> payload) : Settings ! H3Error unsafe {
    var s = Settings {};
    var r = tls.Rd.over(payload);
    var seen = List<int>();
    while !r.isEmpty() {
        let id = quic.getVarint(ref r);
        let v = quic.getVarint(ref r);
        if r.bad { return H3Error.Protocol(H3_FRAME_ERROR, "a truncated SETTINGS frame"); }
        if seen.contains(id) { return H3Error.Protocol(H3_SETTINGS_ERROR, "setting 0x{id:x} twice"); }
        ref seen.push(id);
        // HTTP/2's settings are refused (RFC 9114 7.2.4.1)
        if id == 0x2 || id == 0x3 || id == 0x4 || id == 0x5 { return H3Error.Protocol(H3_SETTINGS_ERROR, "HTTP/2 setting 0x{id:x}"); }
        if id == SETTING_QPACK_MAX_TABLE_CAPACITY { s.qpackTableCapacity = v; }
        else if id == SETTING_MAX_FIELD_SECTION_SIZE { s.maxFieldSectionSize = v; }
        else if id == SETTING_QPACK_BLOCKED_STREAMS { s.qpackBlockedStreams = v; }
        else if id == SETTING_ENABLE_CONNECT_PROTOCOL {
            if v > 1 { return H3Error.Protocol(H3_SETTINGS_ERROR, "SETTINGS_ENABLE_CONNECT_PROTOCOL {v}"); }
            s.connectProtocol = v == 1;
        }
        else if id == SETTING_H3_DATAGRAM || id == SETTING_H3_DATAGRAM_DRAFT {
            if v > 1 { return H3Error.Protocol(H3_SETTINGS_ERROR, "SETTINGS_H3_DATAGRAM {v}"); }
            s.datagram = s.datagram || v == 1;
        }
        else if id == SETTING_ENABLE_WEBTRANSPORT { s.webtransport = s.webtransport || v == 1; }
        else if id == SETTING_WEBTRANSPORT_MAX_SESSIONS { s.webtransport = s.webtransport || v > 0; }
    }
    s
}

// frame encodes a frame: type, length, payload.
fn frame(int typ, view List<u8> payload) : List<u8> {
    var b = tls.Buf.withCapacity(payload.len() + 16);
    quic.putVarint(ref b, typ);
    quic.putVarint(ref b, payload.len());
    ref b.bytes(payload);
    b.toList()
}

fn varintBytes(int v) : List<u8> {
    var b = tls.Buf.new();
    quic.putVarint(ref b, v);
    b.toList()
}

// ---------------------------------------------------------------- reading streams

// readVarintExact reads one variable-length integer from a stream without
// reading past it; null at the end of the stream before its first byte.
async fn readVarintExact(view quic.Stream s) : int? ! H3Error unsafe {
    var b = List<u8>();
    let n = await s.read(ref b, 1)?;
    if n == 0 { return null; }
    let len = 1 << (int(b[0]) >> 6);
    while b.len() < len {
        let k = await s.read(ref b, len - b.len())?;
        if k == 0 { return H3Error.Protocol(H3_FRAME_ERROR, "a stream ends inside a number"); }
    }
    var r = tls.Rd.over(b);
    quic.getVarint(ref r)
}

// Reader reads HTTP/3 frames from a stream, keeping what it read ahead.
struct Reader {
    quic.Stream s;
    List<u8> buf = List<u8>();
    int pos = 0;
    bool eof = false;
    int dataLeft = 0;              // payload of the current DATA frame not yet read

    fn new(quic.Stream s) : Reader { Reader { s: s } }

    fn have(view self) : int { self.buf.len() - self.pos }

    // fill reads more; false at the end of the stream.
    fn fill(ref self) : bool ! H3Error {
        if self.eof { return false; }
        if self.pos > 0 && self.pos >= self.buf.len() / 2 {
            self.buf = self.buf.asSlice().sub(self.pos, self.buf.len()).toList();
            self.pos = 0;
        }
        let n = await self.s.read(ref self.buf, 65536)?;
        if n == 0 { self.eof = true; }
        n > 0
    }

    // varint reads a number; null at the end of the stream before it.
    fn varint(ref self) : int? ! H3Error unsafe {
        if self.have() == 0 && !(ref self.fill())? { return null; }
        let len = 1 << (int(self.buf[self.pos]) >> 6);
        while self.have() < len {
            if !(ref self.fill())? { return H3Error.Protocol(H3_FRAME_ERROR, "a stream ends inside a number"); }
        }
        var r = tls.Rd.of(mem.offset(self.buf.asSlice().data(), self.pos), len);
        self.pos += len;
        quic.getVarint(ref r)
    }

    // exact reads n bytes.
    fn exact(ref self, int n) : List<u8> ! H3Error {
        while self.have() < n {
            if !(ref self.fill())? { return H3Error.Protocol(H3_FRAME_ERROR, "a stream ends inside a frame"); }
        }
        let out = self.buf.asSlice().sub(self.pos, self.pos + n).toList();
        self.pos += n;
        out
    }

    fn skip(ref self, int n) : void ! H3Error {
        var left = n;
        while left > 0 {
            if self.have() == 0 && !(ref self.fill())? { return H3Error.Protocol(H3_FRAME_ERROR, "a stream ends inside a frame"); }
            let k = min(left, self.have());
            self.pos += k;
            left -= k;
        }
    }

    // frameHeader reads a frame's type and length; null at the end.
    fn frameHeader(ref self) : (int, int)? ! H3Error {
        let t = (ref self.varint())?;
        if t == null { return null; }
        let len = (ref self.varint())?;
        if len == null { return H3Error.Protocol(H3_FRAME_ERROR, "a stream ends inside a frame header"); }
        (t, len)
    }

    // data appends the next piece of the body (DATA payloads, at most max
    // bytes) to out; 0 at the end of the message. Trailers are read and
    // dropped, unknown frames skipped.
    fn data(ref self, ref List<u8> out, int max, *Box b) : int ! H3Error unsafe {
        loop {
            if self.dataLeft > 0 {
                if self.have() == 0 && !(ref self.fill())? { return H3Error.Message("the stream ends inside a DATA frame"); }
                let k = min(min(self.dataLeft, max), self.have());
                appendRaw(ref out, mem.offset(self.buf.asSlice().data(), self.pos), k);
                self.pos += k;
                self.dataLeft -= k;
                return k;
            }
            let h = (ref self.frameHeader())?;
            if h == null { return 0; }
            let (typ, len) = h;
            if typ == FRAME_DATA {
                self.dataLeft = len;
            } else if typ == FRAME_HEADERS {
                // trailers: decoded for their QPACK state, not kept
                if len > b[0].opts.maxFieldSectionSize {
                    return H3Error.Protocol(H3_EXCESSIVE_LOAD, "trailers larger than {b[0].opts.maxFieldSectionSize}");
                }
                let block = (ref self.exact(len))?;
                let fields = decodeBlock(b, block, self.s.id)?;
            } else if isControlFrame(typ) {
                return H3Error.Protocol(H3_FRAME_UNEXPECTED, "frame 0x{typ:x} on a request stream");
            } else {
                (ref self.skip(len))?;
            }
        }
    }
}

fn isControlFrame(int typ) : bool {
    typ == FRAME_SETTINGS || typ == FRAME_GOAWAY || typ == FRAME_MAX_PUSH_ID || typ == FRAME_CANCEL_PUSH || typ == 0x2 || typ == 0x6 || typ == 0x8 || typ == 0x9
}

fn appendRaw(ref List<u8> out, *u8 p, int n) unsafe {
    if n <= 0 { return; }
    let len = out.len();
    ref out.reserve(n);
    let d = out.asSlice().data();
    core.memcpy(mem.offset(d, len), p, n);
    mem.write(mem.addr(out), 0, List<u8>.fromRaw(d, len + n, out.capacity()));
}

// ---------------------------------------------------------------- connections

// Box is one HTTP/3 connection's shared state.
struct Box {
    int rc;
    TaskSync sync;
    quic.Connection qc;
    bool server;
    Options opts;
    Settings peer = Settings {};
    bool gotSettings = false;
    Decoder qdec;
    List<quic.Stream> own = List<quic.Stream>();   // control, QPACK encoder, QPACK decoder
    int goaway = -1;                   // the peer's GOAWAY: no requests at or after this stream
    bool sentGoaway = false;
    Map<int, *SessionBox> sessions = Map<int, *SessionBox>();
    List<Task<void>> tasks = List<Task<void>>();
    bool closed = false;
    int handles = 0;                   // client: Client, Exchange and Session values; none left closes it
}

// handleRetain and handleRelease count a client's handles; the last one
// closes the connection (on the application's task, never one of the
// connection's).
fn handleRetain(*Box b) unsafe {
    boxRetain(b);
    core.atomicAdd(mem.addr(b[0].handles), 1);
}

fn handleRelease(*Box b) unsafe {
    if core.atomicAdd(mem.addr(b[0].handles), -1) == 1 && !b[0].server { shutdown(b, H3_NO_ERROR, ""); }
    boxRelease(b);
}

fn boxRetain(*Box b) unsafe { core.atomicAdd(mem.addr(b[0].rc), 1); }

// boxRelease drops a reference; the last closes the connection. Tasks
// of the connection's hold references, so the last one is dropped by a
// handle, never by one of them.
fn boxRelease(*Box b) unsafe {
    if core.atomicAdd(mem.addr(b[0].rc), -1) == 1 {
        for id, s in b[0].sessions { sessionRelease(s); }
        core.taskSyncFree(b[0].sync);
        mem.drop(b, 0);
        mem.free(b);
    }
}

// shutdown closes the connection and stops its tasks, waiting for them.
// The caller holds a reference and is not one of the tasks.
fn shutdown(*Box b, int code, str reason) unsafe {
    b[0].qc.close(code, reason);
    lockBox(b);
    let sessions = b[0].sessions.values();
    for s in sessions { sessionRetain(s); }
    unlockBox(b);
    for s in sessions {
        endSession(s);
        sessionRelease(s);
    }
    loop {
        lockBox(b);
        b[0].closed = true;
        var tasks = b[0].tasks;
        b[0].tasks = List<Task<void>>();
        core.taskSyncNotify(b[0].sync);
        unlockBox(b);
        if tasks.len() == 0 { return; }
        for t in tasks { t.cancel(); }
        // dropping them waits for them
        ref tasks.clear();
    }
}

fn lockBox(*Box b) unsafe { core.taskSyncLock(b[0].sync); }
fn unlockBox(*Box b) unsafe { core.taskSyncUnlock(b[0].sync); }

// fail closes the connection for an HTTP/3 error.
fn fail(*Box b, int code, str reason) unsafe {
    b[0].qc.close(code, reason);
    lockBox(b);
    b[0].closed = true;
    core.taskSyncNotify(b[0].sync);
    unlockBox(b);
}

// failWith closes the connection when e is a connection error.
fn failWith(*Box b, view H3Error e) unsafe {
    match e {
        Protocol(c, r) => fail(b, c, r),
        _ => {},
    }
}

// startConn sets up HTTP/3 on a QUIC connection: this side's control
// and QPACK streams, and the tasks that read the peer's.
async fn startConn(quic.Connection qc, bool server, Options opts) : *Box ! H3Error unsafe {
    let b = mem.alloc<Box>(1);
    mem.write(b, 0, Box { rc: 1, sync: core.taskSyncNew(), qc: qc, server: server, opts: opts, qdec: Decoder.new(opts.qpackTableCapacity) });
    b[0].qdec.maxFieldSection = opts.maxFieldSectionSize;
    match await openOwn(b) {
        Ok(v) => {},
        Err(e) => {
            boxRelease(b);
            return e;
        },
    }
    boxRetain(b);
    let t = spawn uniLoop(b);
    addTask(b, t);
    if opts.webtransport {
        boxRetain(b);
        let d = spawn datagramLoop(b);
        addTask(b, d);
        if !server {
            boxRetain(b);
            let c = spawn clientBidiLoop(b);
            addTask(b, c);
        }
    }
    b
}

// openOwn opens this side's control stream (its type and SETTINGS) and
// QPACK streams.
async fn openOwn(*Box b) : void ! H3Error unsafe {
    let ctl = await b[0].qc.openUniStream(5.s)?;
    var first = varintBytes(STREAM_CONTROL);
    ref first.append(frame(FRAME_SETTINGS, encodeSettings(b[0].opts)));
    await ctl.writeAll(first)?;
    ref b[0].own.push(ctl);
    for typ in [STREAM_QPACK_ENCODER, STREAM_QPACK_DECODER] {
        let s = await b[0].qc.openUniStream(5.s)?;
        await s.writeAll(varintBytes(typ))?;
        ref b[0].own.push(s);
    }
}

// addTask keeps a task of the connection's, dropping finished ones.
fn addTask(*Box b, Task<void> t) unsafe {
    lockBox(b);
    var i = 0;
    while i < b[0].tasks.len() {
        if b[0].tasks[i].done() { ref b[0].tasks.swapRemove(i); } else { i += 1; }
    }
    if b[0].closed { t.cancel(); }
    ref b[0].tasks.push(t);
    unlockBox(b);
}

// uniLoop accepts the peer's unidirectional streams.
async fn uniLoop(*Box b) unsafe {
    defer boxRelease(b);
    loop {
        let s = match await b[0].qc.acceptUniStream() {
            Ok(s) => s,
            Err(e) => { return; },
        };
        boxRetain(b);
        let t = spawn handleUni(b, s);
        addTask(b, t);
    }
}

// handleUni reads a unidirectional stream's type and serves it.
async fn handleUni(*Box b, quic.Stream s) unsafe {
    defer boxRelease(b);
    let typ = match await readVarintExact(s) {
        Ok(t) => t,
        Err(e) => { return; },
    };
    if typ == null { return; }
    match await serveUni(b, s, typ) {
        Ok(v) => {},
        Err(e) => failWith(b, e),
    }
}

async fn serveUni(*Box b, quic.Stream s, int typ) : void ! H3Error {
    if typ == STREAM_CONTROL { return await controlStream(b, s); }
    if typ == STREAM_QPACK_ENCODER { return await encoderStream(b, s); }
    if typ == STREAM_QPACK_DECODER { return await drainStream(b, s); }
    if typ == STREAM_WEBTRANSPORT { return await webtransportUni(b, s); }
    if typ == STREAM_PUSH { return H3Error.Protocol(H3_ID_ERROR, "a push stream, never allowed"); }
    // unknown and reserved stream types are refused, not fatal
    s.stopSending(H3_STREAM_CREATION_ERROR);
}

// drainStream reads and drops the peer's QPACK decoder stream (this
// side's encoder keeps no dynamic table to acknowledge).
async fn drainStream(*Box b, quic.Stream s) : void ! H3Error unsafe {
    var buf = List<u8>();
    loop {
        ref buf.clear();
        let n = match await s.read(ref buf, 65536) {
            Ok(n) => n,
            Err(e) => { return; },
        };
        if n == 0 {
            if b[0].qc.isClosed() { return; }
            return H3Error.Protocol(H3_CLOSED_CRITICAL_STREAM, "the peer closed its QPACK decoder stream");
        }
    }
}

// controlStream reads the peer's control stream: SETTINGS, then GOAWAY
// and frames for push, which is never enabled.
async fn controlStream(*Box b, quic.Stream s) : void ! H3Error unsafe {
    var r = Reader.new(s);
    var first = true;
    loop {
        let h = match ref r.frameHeader() {
            Ok(x) => x,
            Err(e) => {
                if b[0].qc.isClosed() { return; }
                return e;
            },
        };
        if h == null {
            if b[0].qc.isClosed() { return; }
            return H3Error.Protocol(H3_CLOSED_CRITICAL_STREAM, "the peer closed its control stream");
        }
        let (typ, len) = h;
        if first && typ != FRAME_SETTINGS { return H3Error.Protocol(H3_MISSING_SETTINGS, "the control stream does not start with SETTINGS"); }
        let maxCtl = max(b[0].opts.maxFieldSectionSize, 65536);
        if len > maxCtl { return H3Error.Protocol(H3_EXCESSIVE_LOAD, "control frame larger than {maxCtl}"); }
        let payload = (ref r.exact(len))?;
        if typ == FRAME_SETTINGS {
            if !first { return H3Error.Protocol(H3_FRAME_UNEXPECTED, "a second SETTINGS frame"); }
            let st = parseSettings(payload)?;
            lockBox(b);
            b[0].peer = st;
            b[0].gotSettings = true;
            core.taskSyncNotify(b[0].sync);
            unlockBox(b);
        } else if typ == FRAME_GOAWAY {
            var rd = tls.Rd.over(payload);
            let id = quic.getVarint(ref rd);
            if rd.bad || !rd.isEmpty() { return H3Error.Protocol(H3_FRAME_ERROR, "malformed GOAWAY frame"); }
            lockBox(b);
            let bad = b[0].goaway >= 0 && id > b[0].goaway;
            if !bad { b[0].goaway = id; }
            core.taskSyncNotify(b[0].sync);
            unlockBox(b);
            if bad { return H3Error.Protocol(H3_ID_ERROR, "GOAWAY with a larger ID"); }
        } else if typ == FRAME_DATA || typ == FRAME_HEADERS || typ == FRAME_PUSH_PROMISE {
            return H3Error.Protocol(H3_FRAME_UNEXPECTED, "frame 0x{typ:x} on the control stream");
        }
        first = false;
    }
}

// encoderStream feeds the peer's QPACK encoder stream to the decoder.
async fn encoderStream(*Box b, quic.Stream s) : void ! H3Error unsafe {
    var buf = List<u8>();
    loop {
        ref buf.clear();
        let n = match await s.read(ref buf, 65536) {
            Ok(n) => n,
            Err(e) => { return; },
        };
        if n == 0 {
            if b[0].qc.isClosed() { return; }
            return H3Error.Protocol(H3_CLOSED_CRITICAL_STREAM, "the peer closed its QPACK encoder stream");
        }
        lockBox(b);
        let out = ref b[0].qdec.encoderStream(buf);
        unlockBox(b);
        match out {
            Ok(bytes) => { if bytes.len() > 0 { sendDecoder(b, bytes); } },
            Err(e) => { return H3Error.Protocol(QPACK_ENCODER_STREAM_ERROR, e.message()); },
        }
    }
}

// sendDecoder sends QPACK decoder stream instructions.
fn sendDecoder(*Box b, view List<u8> bytes) unsafe {
    if b[0].own.len() < 3 { return; }
    let ignored = b[0].own[2].writeRaw(bytes.asSlice().data(), bytes.len());
}

// decodeBlock decodes a header block of a stream's.
fn decodeBlock(*Box b, view List<u8> block, int streamId) : List<http.Header> ! H3Error unsafe {
    lockBox(b);
    let r = ref b[0].qdec.decode(block, streamId);
    unlockBox(b);
    match r {
        Ok(v) => {
            let (fields, ack) = v;
            if ack.len() > 0 { sendDecoder(b, ack); }
            fields
        },
        Err(e) => H3Error.Protocol(QPACK_DECOMPRESSION_FAILED, e.message()),
    }
}

// waitSettings waits (at most d) for the peer's SETTINGS.
fn waitSettings(*Box b, Duration d) : bool unsafe {
    let deadline = core.nowNanos() + d.nanos;
    lockBox(b);
    while !b[0].gotSettings && !b[0].closed && core.nowNanos() < deadline {
        if core.taskCancelled() { break; }
        let w = quic.waitSlice(b[0].sync, 0);
    }
    let ok = b[0].gotSettings;
    unlockBox(b);
    ok
}

// sendGoaway tells the peer no requests from id on will be served.
fn sendGoaway(*Box b, int id) unsafe {
    lockBox(b);
    let already = b[0].sentGoaway;
    b[0].sentGoaway = true;
    unlockBox(b);
    if already || b[0].own.len() == 0 { return; }
    let f = frame(FRAME_GOAWAY, varintBytes(id));
    let ignored = b[0].own[0].writeRaw(f.asSlice().data(), f.len());
}

// ---------------------------------------------------------------- messages

// isLowerName: a field name HTTP/3 allows (no upper case, no controls,
// a colon only to start a pseudo-header).
fn isLowerName(view str n) : bool {
    if n.len == 0 { return false; }
    var i = 0;
    while i < n.len {
        let c = n.byteAt(i);
        if c >= 65 && c <= 90 { return false; }
        if c <= 32 || c >= 127 || (c == 58 && i > 0) { return false; }
        i += 1;
    }
    true
}

fn isConnectionHeader(view str n) : bool {
    n == "connection" || n == "keep-alive" || n == "proxy-connection" || n == "transfer-encoding" || n == "upgrade"
}

// Pseudo are a message's pseudo-header fields.
struct Pseudo {
    str method = "";
    str scheme = "";
    str authority = "";
    str path = "";
    str protocol = "";
    str status = "";
}

// splitFields separates pseudo-header fields from the rest, checking
// RFC 9114 4.2 and 4.3: lower-case names, pseudo-headers first, known
// and once, no connection-specific fields.
fn splitFields(view List<http.Header> fields, bool request) : (Pseudo, http.Headers) ! H3Error {
    var p = Pseudo {};
    var h = http.Headers.new();
    var regular = false;
    for f in fields {
        if !isLowerName(f.name) { return H3Error.Message("field name {f.name}"); }
        if f.name.startsWith(":") {
            if regular { return H3Error.Message("pseudo-header {f.name} after other fields"); }
            var before = "";
            if request && f.name == ":method" { before = p.method; p.method = f.value; }
            else if request && f.name == ":scheme" { before = p.scheme; p.scheme = f.value; }
            else if request && f.name == ":authority" { before = p.authority; p.authority = f.value; }
            else if request && f.name == ":path" { before = p.path; p.path = f.value; }
            else if request && f.name == ":protocol" { before = p.protocol; p.protocol = f.value; }
            else if !request && f.name == ":status" { before = p.status; p.status = f.value; }
            else { return H3Error.Message("pseudo-header {f.name}"); }
            if before != "" { return H3Error.Message("pseudo-header {f.name} twice"); }
            continue;
        }
        regular = true;
        if isConnectionHeader(f.name) || (f.name == "te" && f.value != "trailers") {
            return H3Error.Message("connection-specific field {f.name}");
        }
        ref h.add(f.name, f.value);
    }
    (p, h)
}

// lowerFields is the fields with their names in lower case, without
// connection-specific ones, as HTTP/3 sends them.
fn lowerFields(view http.Headers h) : List<http.Header> {
    var out = List<http.Header>();
    for f in h.list {
        let n = f.name.toLower();
        if isConnectionHeader(n) || n == "host" || (n == "te" && f.value != "trailers") { continue; }
        ref out.push(http.Header { name: n, value: f.value });
    }
    out
}

fn headersFrame(view List<http.Header> fields) : List<u8> { frame(FRAME_HEADERS, encodeFields(fields)) }

// writeData sends one DATA frame.
async fn writeData(view quic.Stream s, view List<u8> data) : void ! H3Error {
    if data.len() == 0 { return; }
    var f = varintBytes(FRAME_DATA);
    ref f.append(varintBytes(data.len()));
    ref f.append(data);
    await s.writeAll(f)?;
}

fn bytesToStr(view List<u8> b) : str unsafe { core.strFromBytes(b.asSlice().data(), b.len()) }

// readMessageHead reads frames up to the first HEADERS frame and decodes
// it; null when the stream ends first.
async fn readMessageHead(*Box b, ref Reader r) : List<http.Header>? ! H3Error unsafe {
    loop {
        let h = (ref r.frameHeader())?;
        if h == null { return null; }
        let (typ, len) = h;
        if typ == FRAME_HEADERS {
            if len > b[0].opts.maxFieldSectionSize { return H3Error.Message("a header block of {len} bytes"); }
            let block = (ref r.exact(len))?;
            return decodeBlock(b, block, r.s.id)?;
        }
        if typ == FRAME_DATA { return H3Error.Protocol(H3_FRAME_UNEXPECTED, "DATA before HEADERS"); }
        if isControlFrame(typ) { return H3Error.Protocol(H3_FRAME_UNEXPECTED, "frame 0x{typ:x} on a request stream"); }
        (ref r.skip(len))?;
    }
}
