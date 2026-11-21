// Streaming bodies: BodyReader reads a message body as it arrives (a
// request's on the server, a response's on the client), BodyWriter writes
// one as it is produced, and SseWriter / SseReader speak Server-Sent
// Events over them.
//
//   // client: a large download straight to a file
//   let resp = await http.open({ url: "http://host/big.iso" })?;
//   let n = await resp.reader().saveTo("big.iso")?;
//
//   // or chunk by chunk
//   for await chunk in resp.reader().chunks() { consume(chunk); }
//
// Bodies framed by Content-Length, chunked transfer coding (chunk
// extensions and trailer fields are read and dropped) or the end of the
// connection are all read the same way; a gzip or deflate body is decoded
// on the fly when the client asked for that.

import std.io.fs;
import std.io.compression.deflate;

const MODE_DONE = 0;
const MODE_MEM = 1;
const MODE_LENGTH = 2;
const MODE_CHUNKED = 3;
const MODE_EOF = 4;

const READ_CHUNK = 65536;

// BodyState is what copies of a BodyReader share.
struct BodyState {
    int rc;
    net.Stream? s;          // null for a body held in memory
    int mode;
    int length;             // the declared Content-Length, -1 if none
    int left;               // MODE_LENGTH: bytes left; MODE_CHUNKED: left in this chunk
    bool crlf;              // MODE_CHUNKED: a chunk's CRLF comes before the next size line
    int limit;              // the most body bytes allowed (-1: no limit)
    int total;              // body bytes read so far, as sent
    str text;               // MODE_MEM: the body
    int pos;
    bool cont;              // server: send "100 Continue" before reading
    bool started;           // something was read
    bool failed;
    HttpError? error;       // what made it fail
    bool inflating;         // decode gzip or zlib as it arrives
    deflate.Inflater inf;
    List<u8> pending;       // decoded bytes not handed out yet
    int pendPos;
    // client: where the connection goes back when the body is done
    bool pooled;
    Client? client;
    str key;
    bool reusable;          // the connection may carry another request after this body
    int deadline;           // core.nowNanos deadline for the whole exchange, 0 for none
    Duration timeout;       // the per-read timeout
    bool finished;          // the end was reached and handled
}

// BodyReader reads a message body as it arrives. Copies share it.
struct BodyReader {
    priv *BodyState st;
}

fn bodyAlloc(BodyState v) : BodyReader unsafe {
    let p = mem.alloc<BodyState>(1);
    mem.write(p, 0, v);
    BodyReader { st: p }
}

fn bodyState(net.Stream? s, int mode, int length) : BodyState {
    BodyState {
        rc: 1, s: s, mode: mode, length: length, left: mode == MODE_LENGTH ? length : 0, crlf: false, limit: -1, total: 0,
        text: "", pos: 0, cont: false, started: false, failed: false, error: null, inflating: false, inf: deflate.Inflater.new(),
        pending: List<u8>(), pendPos: 0, pooled: false, client: null, key: "", reusable: false, deadline: 0,
        timeout: 0.s, finished: mode == MODE_DONE,
    }
}

// memoryBody is a reader over a body already in memory.
fn memoryBody(str text) : BodyReader {
    var st = bodyState(null, MODE_MEM, text.len);
    st.text = text;
    st.finished = text.isEmpty();
    bodyAlloc(st)
}

// framing works out how a message body is delimited from its header
// fields: (mode, Content-Length). untilEof is for responses, which may run
// to the end of the connection; a request without either field has no
// body. Bad framing (a Transfer-Encoding not ending in chunked on a
// request, a bad or conflicting Content-Length) is net.NetError.Decode.
fn framing(view Headers h, bool untilEof) : (int, int) ! net.NetError {
    let te = h.values("transfer-encoding");
    if te.len > 0 {
        // the last coding must be chunked (RFC 9112 6.3); a request with
        // both fields is refused rather than guessed at (smuggling)
        let all = te.join(",");
        let codings = all.split(",");
        let last = codings[codings.len - 1].trim();
        if !eqFold(last, "chunked") {
            if untilEof { return (MODE_EOF, -1); }
            return net.NetError.Decode;
        }
        if !untilEof && h.has("content-length") { return net.NetError.Decode; }
        return (MODE_CHUNKED, -1);
    }
    let cls = h.values("content-length");
    if cls.len > 0 {
        var n = -1;
        for v in cls {
            for part in v.split(",") {
                let k = parseLength(part.trim());
                if k < 0 || (n >= 0 && k != n) { return net.NetError.Decode; }
                n = k;
            }
        }
        if n == 0 { return (MODE_DONE, 0); }
        return (MODE_LENGTH, n);
    }
    if untilEof { return (MODE_EOF, -1); }
    (MODE_DONE, 0)
}

// parseLength reads a Content-Length: digits only, -1 otherwise.
fn parseLength(str s) : int {
    if s.isEmpty() || s.len > 18 { return -1; }
    var n = 0;
    var i = 0;
    while i < s.len {
        let c = s.byteAt(i);
        if c < 48 || c > 57 { return -1; }
        n = n * 10 + int(c - 48);
        i += 1;
    }
    n
}

fn httpErr(net.NetError e) : HttpError {
    match e {
        Timeout => HttpError.Timeout,
        Cancelled => HttpError.Cancelled,
        TooLarge => HttpError.TooLarge,
        Decode => HttpError.BadResponse,
        Tls(m) => HttpError.Tls(m),
        _ => HttpError.Io,
    }
}

impl BodyReader {
    // read appends at most max bytes of the body to buf and returns how
    // many: 0 at the end.
    async fn read(view self, ref List<u8> buf, int max = 65536) : int ! HttpError unsafe {
        let r = await self.readDecoded(ref buf, max);
        match r {
            Ok(n) => {},
            Err(e) => {
                self.st[0].failed = true;
                if self.st[0].error == null { self.st[0].error = e; }
            },
        }
        r
    }

    priv async fn readDecoded(view self, ref List<u8> buf, int max) : int ! HttpError unsafe {
        let st = self.st;
        if max <= 0 { return 0; }
        if st[0].pendPos < st[0].pending.len {
            var k = st[0].pending.len - st[0].pendPos;
            if k > max { k = max; }
            net.appendBytes(ref buf, mem.offset(st[0].pending.asSlice().data(), st[0].pendPos), k);
            st[0].pendPos += k;
            if st[0].pendPos == st[0].pending.len {
                ref st[0].pending.clear();
                st[0].pendPos = 0;
            }
            return k;
        }
        if !st[0].inflating { return await self.wireRead(ref buf, max); }
        // decode: feed the inflater until it gives something or the body ends
        loop {
            var raw = List<u8>();
            let n = await self.wireRead(ref raw, READ_CHUNK)?;
            if n == 0 {
                match ref st[0].inf.finish() {
                    Ok(v) => {},
                    Err(e) => {
                        st[0].failed = true;
                        return HttpError.BadResponse;
                    },
                }
                return 0;
            }
            let out = match ref st[0].inf.write(raw) {
                Ok(o) => o,
                Err(e) => {
                    st[0].failed = true;
                    return HttpError.BadResponse;
                },
            };
            if out.len == 0 { continue; }
            if out.len <= max {
                net.appendBytes(ref buf, out.asSlice().data(), out.len);
                return out.len;
            }
            net.appendBytes(ref buf, out.asSlice().data(), max);
            net.appendBytes(ref st[0].pending, mem.offset(out.asSlice().data(), max), out.len - max);
            return max;
        }
    }

    // chunk returns the next piece of the body (at most max bytes), empty
    // at the end.
    async fn chunk(view self, int max = 65536) : List<u8> ! HttpError {
        var out = List<u8>();
        await self.read(ref out, max)?;
        out
    }

    // chunks iterates the body a piece at a time: `for await c in
    // body.chunks() { ... }`. It stops at the end or at an error, which
    // error() then reports.
    fn chunks(view self, int max = 65536) : Chunks { Chunks { r: self.clone(), max: max } }

    // readAll reads the rest of the body.
    async fn readAll(view self) : List<u8> ! HttpError {
        var out = List<u8>();
        loop {
            let n = await self.read(ref out, READ_CHUNK)?;
            if n == 0 { return out; }
        }
    }

    // readText reads the rest of the body as text.
    async fn readText(view self) : str ! HttpError unsafe {
        let all = await self.readAll()?;
        core.strFromBytes(all.asSlice().data(), all.len)
    }

    // readLine reads up to the next "\n" and returns the line without its
    // "\n" or "\r\n"; null at the end of the body. TooLarge past maxLen.
    async fn readLine(view self, int maxLen = 1048576) : str? ! HttpError unsafe {
        let st = self.st;
        loop {
            let p = st[0].pending.asSlice().data();
            var i = st[0].pendPos;
            let n = st[0].pending.len;
            while i < n && p[i] != 10 { i += 1; }
            if i < n || (n > st[0].pendPos && st[0].finished) {
                var end = i;
                if end > st[0].pendPos && p[end - 1] == 13 && i < n { end -= 1; }
                let line = core.strFromBytes(mem.offset(p, st[0].pendPos), end - st[0].pendPos);
                st[0].pendPos = i < n ? i + 1 : n;
                if st[0].pendPos == n {
                    ref st[0].pending.clear();
                    st[0].pendPos = 0;
                }
                return line;
            }
            if n - st[0].pendPos > maxLen { return HttpError.TooLarge; }
            if st[0].pendPos > 0 {
                // move what is left to the front before reading more
                var rest = List<u8>();
                net.appendBytes(ref rest, mem.offset(p, st[0].pendPos), n - st[0].pendPos);
                st[0].pending = rest;
                st[0].pendPos = 0;
            }
            var more = List<u8>();
            let got = await self.readFresh(ref more)?;
            if got == 0 {
                if st[0].pending.len == 0 { return null; }
                st[0].finished = true;
                continue;
            }
            net.appendBytes(ref st[0].pending, more.asSlice().data(), got);
        }
    }

    // readFresh reads past the pending bytes.
    priv async fn readFresh(view self, ref List<u8> buf) : int ! HttpError unsafe {
        let st = self.st;
        let keep = st[0].pending;
        let at = st[0].pendPos;
        st[0].pending = List<u8>();
        st[0].pendPos = 0;
        let r = await self.read(ref buf, READ_CHUNK);
        // anything the inflater left over goes after what was pending
        var merged = keep;
        if st[0].pending.len > 0 { net.appendBytes(ref merged, st[0].pending.asSlice().data(), st[0].pending.len); }
        st[0].pending = merged;
        st[0].pendPos = at;
        r
    }

    // saveTo writes the rest of the body to a file, a piece at a time, and
    // returns how many bytes it wrote.
    async fn saveTo(view self, str path) : int ! HttpError unsafe {
        var f = match fs.open(path, .write) {
            Ok(x) => x,
            Err(e) => { return HttpError.Unsupported("cannot write {path}"); },
        };
        defer ref f.close();
        var total = 0;
        var buf = List<u8>();
        loop {
            ref buf.clear();
            let n = await self.read(ref buf, READ_CHUNK)?;
            if n == 0 { return total; }
            match ref f.write(core.strFromBytes(buf.asSlice().data(), n)) {
                Ok(v) => {},
                Err(e) => { return HttpError.Io; },
            }
            total += n;
        }
    }

    // discard reads and drops at most max more bytes; true if the body
    // ended.
    async fn discard(view self, int max = 1048576) : bool {
        var seen = 0;
        var buf = List<u8>();
        while seen <= max {
            ref buf.clear();
            match await self.read(ref buf, READ_CHUNK) {
                Ok(n) => {
                    if n == 0 { return !self.failed(); }
                    seen += n;
                },
                Err(e) => { return false; },
            }
        }
        false
    }

    // isDone reports whether the whole body has been read.
    fn isDone(view self) : bool unsafe { self.st[0].finished && !self.st[0].failed && self.st[0].pendPos >= self.st[0].pending.len }

    // error is what stopped reading the body (too large, cut short,
    // badly framed), or null.
    fn error(view self) : HttpError? unsafe { self.st[0].error }

    fn failed(view self) : bool unsafe { self.st[0].failed }

    // contentLength is the declared Content-Length, -1 when the body is
    // chunked or runs to the end of the connection.
    fn contentLength(view self) : int unsafe { self.st[0].length }

    // started reports whether any of the body was read.
    fn started(view self) : bool unsafe { self.st[0].started }

    // close stops reading: a client's connection is closed rather than
    // kept, as the rest of the body is still on it.
    fn close(view self) unsafe {
        let st = self.st;
        if st[0].finished { return; }
        st[0].finished = true;
        let s = st[0].s;
        if s != null && st[0].pooled { s.close(); }
    }

    // wireRead reads body bytes as they were sent, undoing only the
    // framing.
    priv async fn wireRead(view self, ref List<u8> buf, int max) : int ! HttpError unsafe {
        let st = self.st;
        if st[0].finished || st[0].failed { return 0; }
        if st[0].mode == MODE_MEM {
            var k = st[0].text.len - st[0].pos;
            if k > max { k = max; }
            net.appendBytes(ref buf, mem.offset(st[0].text.cstr(), st[0].pos), k);
            st[0].pos += k;
            st[0].started = true;
            if st[0].pos >= st[0].text.len { st[0].finished = true; }
            return k;
        }
        let s0 = st[0].s;
        if s0 == null || st[0].mode == MODE_DONE {
            self.end(true);
            return 0;
        }
        let s = s0;
        if st[0].deadline > 0 {
            let left = st[0].deadline - core.nowNanos();
            if left <= 0 {
                st[0].failed = true;
                return HttpError.Timeout;
            }
            let per = st[0].timeout.nanos;
            s.setReadTimeout(Duration { nanos: per > 0 && per < left ? per : left });
        }
        if st[0].cont {
            st[0].cont = false;
            match await s.writeText("HTTP/1.1 100 Continue\r\n\r\n") {
                Ok(v) => {},
                Err(e) => { return self.broken(e); },
            }
        }
        st[0].started = true;
        var n = 0;
        if st[0].mode == MODE_LENGTH {
            if st[0].left == 0 {
                self.end(true);
                return 0;
            }
            let k = st[0].left < max ? st[0].left : max;
            n = match await s.read(ref buf, k) {
                Ok(x) => x,
                Err(e) => { return self.broken(e); },
            };
            if n == 0 { return self.broken(net.NetError.Closed); }
            st[0].left -= n;
        } else if st[0].mode == MODE_CHUNKED {
            if st[0].left == 0 {
                match await self.nextChunk(s) {
                    Ok(v) => {},
                    Err(e) => { return self.broken(e); },
                }
                if st[0].left == 0 {
                    self.end(true);
                    return 0;
                }
            }
            let k = st[0].left < max ? st[0].left : max;
            n = match await s.read(ref buf, k) {
                Ok(x) => x,
                Err(e) => { return self.broken(e); },
            };
            if n == 0 { return self.broken(net.NetError.Closed); }
            st[0].left -= n;
        } else {
            n = match await s.read(ref buf, max) {
                Ok(x) => x,
                Err(e) => { return self.broken(e); },
            };
            if n == 0 {
                self.end(false);
                return 0;
            }
        }
        st[0].total += n;
        if st[0].limit >= 0 && st[0].total > st[0].limit {
            st[0].failed = true;
            return HttpError.TooLarge;
        }
        n
    }

    // nextChunk reads a chunk-size line (after the CRLF ending the chunk
    // before), and at the last chunk the trailer section, which it drops.
    priv async fn nextChunk(view self, net.Stream s) : void ! net.NetError unsafe {
        let st = self.st;
        if st[0].crlf {
            let end = await s.readLine(MAX_HEADER_LINE)?;
            if !end.isEmpty() { return net.NetError.Decode; }
            st[0].crlf = false;
        }
        let line = await s.readLine(MAX_HEADER_LINE)?;
        var sizeText = line;
        let semi = line.find(";");
        if semi != null { sizeText = line.sub(0, semi); }
        sizeText = sizeText.trim();
        if sizeText.isEmpty() { return net.NetError.Decode; }
        var n = 0;
        var i = 0;
        while i < sizeText.len {
            let d = hexVal(sizeText.byteAt(i));
            if d < 0 || n > 0x7ffffffffffff { return net.NetError.Decode; }
            n = n * 16 + d;
            i += 1;
        }
        if n == 0 {
            // trailer fields: read and dropped, within the header limits
            var count = 0;
            loop {
                let t = await s.readLine(MAX_HEADER_LINE)?;
                if t.isEmpty() { break; }
                count += 1;
                if count > MAX_HEADERS { return net.NetError.TooLarge; }
            }
            return;
        }
        if st[0].limit >= 0 && st[0].total + n > st[0].limit { return net.NetError.TooLarge; }
        st[0].left = n;
        st[0].crlf = true;
    }

    // end marks the body read; a client's connection goes back to its pool
    // when the body ended where its framing said (clean).
    priv fn end(view self, bool clean) unsafe {
        let st = self.st;
        if st[0].finished { return; }
        st[0].finished = true;
        if !st[0].pooled { return; }
        let s0 = st[0].s;
        if s0 == null { return; }
        let c = st[0].client;
        if clean && st[0].reusable && c != null && c.keepAlive {
            c.putIdle(st[0].key, s0);
        } else {
            s0.close();
        }
    }

    priv fn broken(view self, net.NetError e) : HttpError unsafe {
        let st = self.st;
        st[0].failed = true;
        st[0].finished = true;
        let s0 = st[0].s;
        if s0 != null && st[0].pooled { s0.close(); }
        httpErr(e)
    }

    fn clone(view self) : BodyReader unsafe {
        core.atomicAdd(mem.addr(self.st[0].rc), 1);
        BodyReader { st: self.st }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.st[0].rc), -1) == 1 {
            // a client body dropped before its end: the connection is not reusable
            let st = self.st;
            let s0 = st[0].s;
            if !st[0].finished && st[0].pooled && s0 != null { s0.close(); }
            mem.drop(st, 0);
            mem.free(st);
        }
    }

    fn format(view self, ref StrBuf b, str spec) unsafe { ref b.write("BodyReader({self.st[0].total} read)"); }
}

// Chunks iterates a body a piece at a time (BodyReader.chunks). An error
// ends the iteration; BodyReader.error tells it from the end.
struct Chunks {
    priv BodyReader r;
    priv int max;
}

impl Chunks {
    fn next(ref self) : List<u8>? {
        if self.r.failed() { return null; }
        match await self.r.chunk(self.max) {
            Ok(c) => {
                if c.len == 0 { return null; }
                c
            },
            Err(e) => null,
        }
    }

    // err is the error that ended the iteration, or null if the body ended.
    fn err(view self) : HttpError? { self.r.error() }
}

// ---------------------------------------------------------------- writing

const W_CHUNKED = 0;
const W_LENGTH = 1;
const W_RAW = 2;        // to the end of the connection (HTTP/1.0 clients)
const W_DISCARD = 3;    // HEAD: the body is not sent
const W_MEMORY = 4;     // no connection: the body is kept (Request.stream outside a server)

const WBUF_SIZE = 16384;

struct WriterState {
    int rc;
    net.Stream? s;
    int mode;
    int length;             // W_LENGTH: the declared length
    int written;            // body bytes written so far
    StrBuf buf;             // not sent yet
    bool finished;
    bool failed;
}

// BodyWriter writes a message body as it is produced: in chunks
// (Transfer-Encoding: chunked) unless the length was declared. Writes are
// buffered up to 16 KiB; flush sends what is buffered at once. Copies
// share it.
struct BodyWriter {
    priv *WriterState st;
}

fn writerNew(net.Stream? s, int mode, int length) : BodyWriter unsafe {
    let p = mem.alloc<WriterState>(1);
    mem.write(p, 0, WriterState { rc: 1, s: s, mode: mode, length: length, written: 0, buf: StrBuf.new(), finished: false, failed: false });
    BodyWriter { st: p }
}

impl BodyWriter {
    // write adds bytes to the body.
    async fn write(view self, view List<u8> data) : void ! HttpError unsafe {
        await self.writeRaw(data.asSlice().data(), data.len)
    }

    // writeText adds the bytes of s to the body.
    async fn writeText(view self, str s) : void ! HttpError unsafe { await self.writeRaw(s.cstr(), s.len) }

    // writeRaw adds n bytes at p to the body.
    async unsafe fn writeRaw(view self, *u8 p, int n) : void ! HttpError {
        let st = self.st;
        if st[0].finished { return HttpError.Unsupported("write after the body was finished"); }
        if st[0].failed { return HttpError.Io; }
        if n <= 0 { return; }
        if st[0].mode == W_LENGTH && st[0].written + n > st[0].length { return HttpError.Unsupported("body longer than its Content-Length"); }
        st[0].written += n;
        if st[0].mode == W_DISCARD { return; }
        if st[0].mode == W_MEMORY || st[0].buf.len() + n <= WBUF_SIZE {
            ref st[0].buf.writeBytes(p, n);
            return;
        }
        await self.flush()?;
        if n >= WBUF_SIZE {
            await self.send(p, n)?;
            return;
        }
        ref st[0].buf.writeBytes(p, n);
    }

    // flush sends what is buffered now, as one chunk.
    async fn flush(view self) : void ! HttpError unsafe {
        let st = self.st;
        if st[0].mode == W_MEMORY || st[0].buf.len() == 0 { return; }
        let data = ref st[0].buf.take();
        await self.send(data.cstr(), data.len)
    }

    // finish flushes and ends the body (the last chunk when chunked). The
    // server and client call it after the producer returns.
    async fn finish(view self) : void ! HttpError unsafe {
        let st = self.st;
        if st[0].finished { return; }
        await self.flush()?;
        st[0].finished = true;
        if st[0].mode == W_LENGTH && st[0].written != st[0].length { return HttpError.Unsupported("body shorter than its Content-Length"); }
        if st[0].mode != W_CHUNKED { return; }
        let s = st[0].s;
        if s == null { return; }
        match await s.writeText("0\r\n\r\n") {
            Ok(v) => {},
            Err(e) => {
                st[0].failed = true;
                return httpErr(e);
            },
        }
    }

    // written is how many body bytes have been written.
    fn written(view self) : int unsafe { self.st[0].written }

    // memoryBody is what a W_MEMORY writer collected.
    fn memoryBody(view self) : str unsafe { self.st[0].buf.str() }

    fn isFinished(view self) : bool unsafe { self.st[0].finished }
    fn failed(view self) : bool unsafe { self.st[0].failed }

    // send puts n bytes on the connection, framed.
    priv async fn send(view self, *u8 p, int n) : void ! HttpError unsafe {
        let st = self.st;
        let s = st[0].s;
        if s == null { return; }
        var r = net.NetError.Closed;
        var ok = true;
        if st[0].mode == W_CHUNKED {
            if n <= 65536 {
                var b = StrBuf.withCapacity(n + 16);
                ref b.write("{n:x}\r\n");
                ref b.writeBytes(p, n);
                ref b.write("\r\n");
                let all = ref b.take();
                match await s.writeText(all) {
                    Ok(v) => {},
                    Err(e) => { r = e; ok = false; },
                }
            } else {
                match await s.writeText("{n:x}\r\n") {
                    Ok(v) => {},
                    Err(e) => { r = e; ok = false; },
                }
                if ok {
                    match await s.writeRaw(p, n) {
                        Ok(v) => {},
                        Err(e) => { r = e; ok = false; },
                    }
                }
                if ok {
                    match await s.writeText("\r\n") {
                        Ok(v) => {},
                        Err(e) => { r = e; ok = false; },
                    }
                }
            }
        } else {
            match await s.writeRaw(p, n) {
                Ok(v) => {},
                Err(e) => { r = e; ok = false; },
            }
        }
        if !ok {
            st[0].failed = true;
            return httpErr(r);
        }
    }

    fn clone(view self) : BodyWriter unsafe {
        core.atomicAdd(mem.addr(self.st[0].rc), 1);
        BodyWriter { st: self.st }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.st[0].rc), -1) == 1 {
            mem.drop(self.st, 0);
            mem.free(self.st);
        }
    }
}

// Producer writes a body as it is produced: a request's upload on the
// client (Request.upload), made with http.producer.
struct Producer {
    bool on = false;
    int length = -1;        // the body's length if known (sent as Content-Length), else -1 (chunked)
    fn(BodyWriter) : void ! HttpError write = noProducer;
}

fn noProducer(BodyWriter w) : void ! HttpError {}

// producer makes a Producer from a function that writes the body.
fn producer(fn(BodyWriter) : void ! HttpError write, int length = -1) : Producer {
    Producer { on: true, length: length, write: write }
}

// ---------------------------------------------------------------- Server-Sent Events

// Event is one Server-Sent Event (the HTML standard's text/event-stream).
struct Event {
    str data = "";
    str event = "";         // the event type; "" is "message"
    str id = "";
    int retry = 0;          // reconnection time in ms; 0: not sent
}

// SseWriter sends events on a text/event-stream response (see
// Request.sse); each one is flushed as it is sent.
struct SseWriter {
    BodyWriter w;
}

impl SseWriter {
    // send sends one event. Lines of data become one "data:" line each.
    async fn send(view self, view Event e) : void ! HttpError {
        var b = StrBuf.new();
        if !e.event.isEmpty() { ref b.write("event: {oneLine(e.event)}\n"); }
        if !e.id.isEmpty() { ref b.write("id: {oneLine(e.id)}\n"); }
        if e.retry > 0 { ref b.write("retry: {e.retry}\n"); }
        for line in e.data.split("\n") {
            ref b.write("data: ");
            ref b.write(line.endsWith("\r") ? line.sub(0, line.len - 1) : line);
            ref b.write("\n");
        }
        ref b.write("\n");
        await self.w.writeText(ref b.take())?;
        await self.w.flush()
    }

    // data sends an event of type "message" with data.
    async fn data(view self, str data) : void ! HttpError { await self.send(Event { data: data }) }

    // event sends an event of the given type.
    async fn event(view self, str name, str data) : void ! HttpError { await self.send(Event { event: name, data: data }) }

    // comment sends a comment line, which clients ignore: a keep-alive.
    async fn comment(view self, str text = "") : void ! HttpError {
        await self.w.writeText(": {oneLine(text)}\n\n")?;
        await self.w.flush()
    }
}

fn oneLine(str s) : str { s.replace("\r", "").replace("\n", " ") }

// SseReader reads events from a text/event-stream body: `for await e in
// http.SseReader.of(resp.reader()) { ... }`. Copies share it.
struct SseReader {
    priv BodyReader r;
    priv *SseState st;
}

struct SseState {
    int rc;
    str lastId;
}

impl SseReader {
    fn of(BodyReader r) : SseReader unsafe {
        let p = mem.alloc<SseState>(1);
        mem.write(p, 0, SseState { rc: 1, lastId: "" });
        SseReader { r: r, st: p }
    }

    // next is the next event; null at the end of the stream or at an
    // error (see err).
    fn next(ref self) : Event? unsafe {
        var data = StrBuf.new();
        var hasData = false;
        var ev = Event {};
        loop {
            let line = match await self.r.readLine() {
                Ok(l) => l,
                Err(e) => { return null; },
            };
            if line == null { return null; }
            if line.isEmpty() {
                if !hasData {
                    ev = Event {};
                    continue;
                }
                ev.data = ref data.take();
                if ev.id.isEmpty() { ev.id = self.st[0].lastId; }
                return ev;
            }
            if line.startsWith(":") { continue; }
            let colon = line.find(":");
            let name = colon == null ? line : line.sub(0, colon);
            var value = colon == null ? "" : line.sub(colon + 1, line.len);
            if value.startsWith(" ") { value = value.sub(1, value.len); }
            if name == "data" {
                if hasData { ref data.write("\n"); }
                ref data.write(value);
                hasData = true;
            } else if name == "event" {
                ev.event = value;
            } else if name == "id" {
                if !value.contains("\u{0}") {
                    ev.id = value;
                    self.st[0].lastId = value;
                }
            } else if name == "retry" {
                let n = parseLength(value);
                if n >= 0 { ev.retry = n; }
            }
        }
    }

    // err is the error that ended the stream, or null.
    fn err(view self) : HttpError? { self.r.error() }

    // lastEventId is the last id seen, for Last-Event-ID on reconnecting.
    fn lastEventId(view self) : str unsafe { self.st[0].lastId }

    fn clone(view self) : SseReader unsafe {
        core.atomicAdd(mem.addr(self.st[0].rc), 1);
        SseReader { r: self.r, st: self.st }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.st[0].rc), -1) == 1 {
            mem.drop(self.st, 0);
            mem.free(self.st);
        }
    }
}
