// std.stream: working with streams of values and bytes (what tokio-util
// and futures-util add to Tokio).
//
// A stream here is any iterator: a type with next(ref self) : T?, such as
// a Chan, a sync.Subscriber, or the frame and line readers below. In a
// task, next may wait (for a socket, a channel) without holding a thread,
// so these are async streams; `for x in it` and std.linq's queries
// (linq.fromIter(it).where(...).select(...)) work on them as on any
// iterator. This module adds what needs more than one task: merge,
// forward, buffered and bufferUnordered; and codecs that turn a byte
// stream into frames: length-delimited frames, lines and chunks, and back.

import std.net;
import std.sync;

// ---------------------------------------------------------------- combinators

// forward sends every value of it to `to` and returns how many it sent;
// it stops early if the channel closes.
fn forward<I, T>(I it, Sender<T> to) : int {
    var n = 0;
    loop {
        let v = ref it.next();
        if v == null { return n; }
        if !to.send(v) { return n; }
        n += 1;
    }
}

async fn forwardTask<I, T>(I it, Sender<T> to) : int { forward(mem.take(it), to) }

// merge pulls from all of sources at once and yields their values as they
// come, on a channel that closes when every source has ended.
fn merge<I, T>(List<I> sources, int capacity = 64) : Chan<T> {
    let out = Chan<T>.new(capacity);
    let tx = out.sender();
    for s in sources {
        let t = spawn forwardTask(s, tx.clone());
        t.detach();
    }
    out
}

struct Indexed<T> {
    int i;
    T v;
}

async fn mapOne<T, U>(fn(T) : U f, T v, int i, Sender<Indexed<U>> to, sync.Semaphore sem) {
    let r = f(v);
    to.send(Indexed<U> { i: i, v: r });
    sem.release(1);
}

async fn feed<I, T, U>(I it, fn(T) : U f, int n, Sender<Indexed<U>> to) unsafe {
    let sem = sync.Semaphore.new(n);
    var i = 0;
    loop {
        let v = ref it.next();
        if v == null { break; }
        if !sem.acquire(1) { break; }
        let t = spawn mapOne(f, v, i, to.clone(), sem.clone());
        t.detach();
        i += 1;
    }
}

async fn reorder<U>(Chan<Indexed<U>> from, Sender<U> to) {
    var pending = Map<int, U>();
    var want = 0;
    for x in from {
        ref pending.set(x.i, x.v);
        loop {
            let v = ref pending.remove(want);
            if v == null { break; }
            if !to.send(v) { return; }
            want += 1;
        }
    }
}

async fn unwrapIndexed<U>(Chan<Indexed<U>> from, Sender<U> to) {
    for x in from {
        if !to.send(x.v) { return; }
    }
}

// buffered runs f on the values of it, up to n at once (each in a task of
// its own), and yields the results in the order of the values. The tasks
// are detached and may outlive the caller, so f must not capture the
// caller's locals (the compiler rejects such a lambda).
fn buffered<I, T, U>(I it, int n, fn(T) : U f) : Chan<U> unsafe {
    let mid = Chan<Indexed<U>>.new(n < 1 ? 1 : n);
    let out = Chan<U>.new(n < 1 ? 1 : n);
    let a = spawn feed(it, f, n < 1 ? 1 : n, mid.sender());
    a.detach();
    let b = spawn reorder(mid, out.sender());
    b.detach();
    out
}

// bufferUnordered is buffered yielding each result as soon as it is ready.
fn bufferUnordered<I, T, U>(I it, int n, fn(T) : U f) : Chan<U> unsafe {
    let mid = Chan<Indexed<U>>.new(n < 1 ? 1 : n);
    let out = Chan<U>.new(n < 1 ? 1 : n);
    let a = spawn feed(it, f, n < 1 ? 1 : n, mid.sender());
    a.detach();
    let b = spawn unwrapIndexed(mid, out.sender());
    b.detach();
    out
}

// ---------------------------------------------------------------- codecs

// LengthCodec frames messages with a length prefix (tokio-util's
// LengthDelimitedCodec): prefixBytes (1, 2, 4 or 8) of length, big- or
// little-endian, then that many bytes. A frame longer than maxFrame is an
// error, so a peer cannot make the reader allocate without bound.
struct LengthCodec {
    int prefixBytes = 4;
    bool bigEndian = true;
    int maxFrame = 8388608;
}

fn lengthDelimited() : LengthCodec { LengthCodec {} }

impl LengthCodec {
    // read reads one frame; null when the stream ends cleanly before one.
    async fn read(view self, view net.Stream s) : List<u8>? ! net.NetError {
        if s.buffered() == 0 {
            match await s.waitReadable(0.s) {
                Ok(ready) => {},
                Err(e) => { return e; },
            }
        }
        var head = List<u8>();
        match await s.read(ref head, self.prefixBytes) {
            Ok(n) => { if n == 0 { return null; } },
            Err(e) => match e {
                Closed => { return null; },
                _ => { return e; },
            },
        }
        if head.len() < self.prefixBytes {
            let rest = (await s.readExact(self.prefixBytes - head.len()))?;
            ref head.append(rest);
        }
        var n = 0;
        var i = 0;
        while i < self.prefixBytes {
            let b = int(head[self.bigEndian ? i : self.prefixBytes - 1 - i]);
            n = (n << 8) | b;
            i += 1;
        }
        if n < 0 || n > self.maxFrame { return net.NetError.Io("frame of {n} bytes is over the limit of {self.maxFrame}"); }
        if n == 0 { return List<u8>(); }
        (await s.readExact(n))?
    }

    // write writes data as one frame.
    async fn write(view self, view net.Stream s, view List<u8> data) : void ! net.NetError {
        if self.prefixBytes != 1 && self.prefixBytes != 2 && self.prefixBytes != 4 && self.prefixBytes != 8 {
            return net.NetError.Io("invalid prefix length {self.prefixBytes}");
        }
        if self.prefixBytes < 8 {
            let maxPrefix = (1 << (8 * self.prefixBytes)) - 1;
            if data.len() > maxPrefix {
                return net.NetError.Io("frame of {data.len()} bytes does not fit in {self.prefixBytes} prefix bytes");
            }
        }
        if data.len() > self.maxFrame { return net.NetError.Io("frame of {data.len()} bytes is over the limit of {self.maxFrame}"); }
        var out = List<u8>();
        ref out.reserve(self.prefixBytes + data.len());
        var i = 0;
        while i < self.prefixBytes {
            let shift = 8 * (self.bigEndian ? self.prefixBytes - 1 - i : i);
            ref out.push(u8.wrap((data.len() >> shift) & 255));
            i += 1;
        }
        ref out.append(data);
        (await s.writeAll(out))?
    }

    // frames reads frames until the stream ends (see FrameIter.err).
    fn frames(self, net.Stream s) : FrameIter { FrameIter { codec: self, s: s, error: null } }
}

// FrameIter yields the frames of a stream; after it ends, err() tells an
// error from a clean end.
struct FrameIter {
    priv LengthCodec codec;
    priv net.Stream s;
    priv net.NetError? error;
}

impl FrameIter {
    fn next(ref self) : List<u8>? {
        if self.error != null { return null; }
        match await self.codec.read(self.s) {
            Ok(f) => f,
            Err(e) => {
                self.error = e;
                null
            },
        }
    }

    fn err(view self) : net.NetError? { self.error }
}

// lines reads a stream line by line (tokio-util's LinesCodec): without
// the \n or \r\n, until the stream ends. A line over maxLen ends it with
// an error (see LineIter.err).
fn lines(net.Stream s, int maxLen = 1048576) : LineIter { LineIter { s: s, maxLen: maxLen, error: null } }

struct LineIter {
    priv net.Stream s;
    priv int maxLen;
    priv net.NetError? error;
}

impl LineIter {
    fn next(ref self) : str? {
        if self.error != null { return null; }
        match await self.s.readLine(self.maxLen) {
            Ok(l) => l,
            Err(e) => {
                match e {
                    Closed => {},
                    _ => { self.error = e; },
                }
                null
            },
        }
    }

    fn err(view self) : net.NetError? { self.error }
}

// chunks reads a stream as chunks of at most size bytes, as they arrive
// (tokio-util's ReaderStream).
fn chunks(net.Stream s, int size = 65536) : ChunkIter { ChunkIter { s: s, size: size, error: null } }

struct ChunkIter {
    priv net.Stream s;
    priv int size;
    priv net.NetError? error;
}

impl ChunkIter {
    fn next(ref self) : List<u8>? {
        if self.error != null { return null; }
        var buf = List<u8>();
        match await self.s.read(ref buf, self.size) {
            Ok(n) => n == 0 ? null : buf,
            Err(e) => {
                match e {
                    Closed => {},
                    _ => { self.error = e; },
                }
                null
            },
        }
    }

    fn err(view self) : net.NetError? { self.error }
}

// ChunkReader reads bytes from a stream of chunks (tokio-util's
// StreamReader): it is to a ChunkIter, a Chan<List<u8>> or any iterator
// of byte lists what a socket is to its bytes.
struct ChunkReader<I> {
    priv I it;
    priv List<u8> buf;
    priv int pos;
    priv bool done;
}

fn chunkReader<I>(I it) : ChunkReader<I> { ChunkReader<I> { it: mem.take(it), buf: List<u8>(), pos: 0, done: false } }

impl<I> ChunkReader<I> {
    // fill makes sure some bytes are buffered; false at the end.
    fn fill(ref self) : bool {
        while self.pos >= self.buf.len() {
            if self.done { return false; }
            let c = ref self.it.next();
            if c == null {
                self.done = true;
                return false;
            }
            self.buf = c;
            self.pos = 0;
        }
        true
    }

    // read returns up to max bytes, waiting for some; empty at the end.
    fn read(ref self, int max = 65536) : List<u8> {
        if max <= 0 || !ref self.fill() { return List<u8>(); }
        let n = min(max, self.buf.len() - self.pos);
        let start = self.pos;
        self.pos += n;
        self.buf.sub(start, start + n).toList()
    }

    // readExact returns exactly n bytes, or null if the stream ends first.
    fn readExact(ref self, int n) : List<u8>? {
        if n <= 0 { return List<u8>(); }
        var out = List<u8>.withCapacity(n);
        while out.len() < n {
            if !ref self.fill() { return null; }
            let k = min(n - out.len(), self.buf.len() - self.pos);
            unsafe {
                let dst = mem.offset(out.asSlice().data(), out.len());
                let src = mem.offset(self.buf.asSlice().data(), self.pos);
                core.memcpy(dst, src, k);
                mem.write(mem.addr(out), 0, List<u8>.fromRaw(out.asSlice().data(), out.len() + k, out.capacity()));
            }
            self.pos += k;
        }
        out
    }

    // readLine returns the next line without its \n or \r\n; null at the end.
    fn readLine(ref self) : str? {
        var b = StrBuf.new();
        var any = false;
        loop {
            if !ref self.fill() { return any ? ref b.take() : null; }
            any = true;
            let n = self.buf.len();
            let p = self.buf.asSlice().data();
            var i = self.pos;
            while i < n && self.buf[i] != u8(10) {
                i += 1;
            }
            if i > self.pos {
                unsafe {
                    ref b.writeBytes(mem.offset(p, self.pos), i - self.pos);
                }
            }
            if i < n {
                self.pos = i + 1;
                if b.len() > 0 && b.byteAt(b.len() - 1) == u8(13) {
                    ref b.truncate(b.len() - 1);
                }
                return ref b.take();
            }
            self.pos = n;
        }
    }

    // readAll returns everything left.
    fn readAll(ref self) : List<u8> {
        var out = List<u8>();
        while ref self.fill() {
            ref out.append(self.buf.sub(self.pos, self.buf.len()).toList());
            self.pos = self.buf.len();
        }
        out
    }
}
