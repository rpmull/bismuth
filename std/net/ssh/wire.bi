// The SSH wire encoding (RFC 4251 section 5): big-endian integers,
// length-prefixed strings, mpints and comma-separated name-lists. Writer
// builds a message on a StrBuf; Reader walks one in place.

// Writer builds an SSH message.
struct Writer {
    priv StrBuf b;

    fn new() : Writer { Writer { b: StrBuf.new() } }

    fn withCapacity(int n) : Writer { Writer { b: StrBuf.withCapacity(n) } }

    // msg starts a message with its type byte.
    fn msg(int t) : Writer {
        var w = Writer.new();
        ref w.byte(t);
        w
    }

    fn len(view self) : int { self.b.len() }

    fn rawData(view self) : *u8 { self.b.rawData() }

    fn byte(ref self, int v) { ref self.b.writeByte(u8.wrap(v)); }

    fn boolean(ref self, bool v) { ref self.b.writeByte(v ? 1 : 0); }

    fn uint32(ref self, int v) unsafe {
        var [4]u8 t;
        t[0] = u8.wrap(v >> 24);
        t[1] = u8.wrap(v >> 16);
        t[2] = u8.wrap(v >> 8);
        t[3] = u8.wrap(v);
        ref self.b.writeBytes(mem.cast<u8>(mem.addr(t)), 4);
    }

    fn uint64(ref self, int v) {
        ref self.uint32(v >> 32);
        ref self.uint32(v);
    }

    // raw appends bytes without a length.
    fn raw(ref self, view List<u8> data) unsafe { ref self.b.writeBytes(data.asSlice().data(), data.len()); }

    unsafe fn rawPtr(ref self, *u8 p, int n) { ref self.b.writeBytes(p, n); }

    // string appends a length-prefixed byte string.
    fn string(ref self, view List<u8> data) unsafe {
        ref self.uint32(data.len());
        ref self.b.writeBytes(data.asSlice().data(), data.len());
    }

    unsafe fn stringPtr(ref self, *u8 p, int n) {
        ref self.uint32(n);
        ref self.b.writeBytes(p, n);
    }

    // str appends text as a string.
    fn text(ref self, view str s) unsafe {
        ref self.uint32(s.len());
        ref self.b.writeBytes(s.cstr(), s.len());
    }

    // nameList appends names joined with commas.
    fn nameList(ref self, view List<str> names) { ref self.text(names.asSlice().join(",")); }

    // mpint appends a non-negative integer given as its big-endian
    // magnitude: leading zeros dropped, and a zero byte added when the top
    // bit is set.
    fn mpint(ref self, view List<u8> mag) unsafe {
        let p = mag.asSlice().data();
        var i = 0;
        while i < mag.len() && p[i] == 0 { i += 1; }
        let n = mag.len() - i;
        if n == 0 {
            ref self.uint32(0);
            return;
        }
        let pad = (p[i] & 0x80) != 0;
        ref self.uint32(pad ? n + 1 : n);
        if pad { ref self.b.writeByte(0); }
        ref self.b.writeBytes(mem.offset(p, i), n);
    }

    // bytes is a copy of the message.
    fn bytes(view self) : List<u8> unsafe { copyBytes(self.b.rawData(), self.b.len()) }

    fn clear(ref self) { ref self.b.clear(); }
}

// copyBytes copies the n bytes at p into a new list.
fn copyBytes(*u8 p, int n) : List<u8> unsafe {
    let cap = n > 0 ? n : 1;
    let out = mem.alloc<u8>(cap);
    if n > 0 { core.memcpy(out, p, n); }
    List<u8>.fromRaw(out, n, cap)
}

fn dataOf(view List<u8> b) : *u8 unsafe { b.asSlice().data() }

fn be32At(*u8 p) : int unsafe { (int(p[0]) << 24) | (int(p[1]) << 16) | (int(p[2]) << 8) | int(p[3]) }

fn putBe32(*u8 p, int v) unsafe {
    p[0] = u8.wrap(v >> 24);
    p[1] = u8.wrap(v >> 16);
    p[2] = u8.wrap(v >> 8);
    p[3] = u8.wrap(v);
}

// Reader reads an SSH message in place: the bytes must outlive it.
struct Reader {
    priv *u8 p;
    priv int n;
    priv int pos;

    unsafe fn new(*u8 p, int n) : Reader { Reader { p: p, n: n, pos: 0 } }

    // over reads a list; the list must stay alive and unchanged.
    fn over(view List<u8> data) : Reader unsafe { Reader { p: data.asSlice().data(), n: data.len(), pos: 0 } }

    fn remaining(view self) : int { self.n - self.pos }

    fn isEmpty(view self) : bool { self.pos >= self.n }

    priv fn short(view self, str what) : SshError { SshError.Protocol("truncated {what}") }

    fn byte(ref self) : int ! SshError unsafe {
        if self.pos >= self.n { return self.short("byte"); }
        let v = int(self.p[self.pos]);
        self.pos += 1;
        v
    }

    fn boolean(ref self) : bool ! SshError { ref self.byte()? != 0 }

    fn uint32(ref self) : int ! SshError unsafe {
        if self.n - self.pos < 4 { return self.short("uint32"); }
        let v = be32At(mem.offset(self.p, self.pos));
        self.pos += 4;
        v
    }

    fn uint64(ref self) : int ! SshError {
        let hi = ref self.uint32()?;
        let lo = ref self.uint32()?;
        (hi << 32) | lo
    }

    // stringPtr reads a string's length and returns where its bytes are.
    unsafe fn stringPtr(ref self) : (*u8, int) ! SshError {
        let len = ref self.uint32()?;
        if len > self.n - self.pos { return self.short("string"); }
        let at = mem.offset(self.p, self.pos);
        self.pos += len;
        (at, len)
    }

    // string reads a string as bytes.
    fn string(ref self) : List<u8> ! SshError unsafe {
        let (p, len) = ref self.stringPtr()?;
        copyBytes(p, len)
    }

    // str reads a string as text.
    fn text(ref self) : str ! SshError unsafe {
        let (p, len) = ref self.stringPtr()?;
        core.strFromBytes(p, len)
    }

    // nameList reads a comma-separated name-list.
    fn nameList(ref self) : List<str> ! SshError {
        let s = ref self.text()?;
        if s.isEmpty() { return List<str>(); }
        s.split(",")
    }

    // mpint reads a non-negative mpint as its big-endian magnitude, without
    // leading zeros. Negative values are refused.
    fn mpint(ref self) : List<u8> ! SshError unsafe {
        let (p, len) = ref self.stringPtr()?;
        if len > 0 && (p[0] & 0x80) != 0 { return SshError.Protocol("negative mpint"); }
        var i = 0;
        while i < len && p[i] == 0 { i += 1; }
        copyBytes(mem.offset(p, i), len - i)
    }

    // rest returns the bytes not read yet.
    fn rest(ref self) : List<u8> unsafe {
        let out = copyBytes(mem.offset(self.p, self.pos), self.n - self.pos);
        self.pos = self.n;
        out
    }

    fn skip(ref self, int k) : void ! SshError {
        if k > self.n - self.pos { return self.short("data"); }
        self.pos += k;
    }

    // finish fails when bytes are left over.
    fn finish(view self, str what) : void ! SshError {
        if self.pos != self.n { return SshError.Protocol("{what}: {self.n - self.pos} bytes left over"); }
    }
}

// stringOf encodes data as an SSH string.
fn stringOf(view List<u8> data) : List<u8> {
    var w = Writer.new();
    ref w.string(data);
    w.bytes()
}

// mpintOf encodes a big-endian magnitude as an SSH mpint (length included).
fn mpintOf(view List<u8> mag) : List<u8> {
    var w = Writer.new();
    ref w.mpint(mag);
    w.bytes()
}

// hasName reports whether a name-list holds name.
fn hasName(view List<str> names, view str name) : bool {
    for n in names { if n == name { return true; } }
    false
}

// sameBytes compares two byte lists (not secret: blobs and names).
fn sameBytes(view List<u8> a, view List<u8> b) : bool unsafe {
    a.len() == b.len() && (a.len() == 0 || core.memcmp(dataOf(a), dataOf(b), a.len()) == 0)
}

// ByteQueue is a byte buffer that fills at the end and drains from the
// front, with memcpy: the channels' and SFTP's input.
struct ByteQueue {
    priv *u8 p;
    priv int start;
    priv int end;
    priv int cap;

    fn new() : ByteQueue unsafe { ByteQueue { p: mem.null<u8>(), start: 0, end: 0, cap: 0 } }

    fn len(view self) : int { self.end - self.start }

    // data is where the queued bytes start, valid until the next push.
    unsafe fn data(view self) : *u8 { mem.offset(self.p, self.start) }

    unsafe fn push(ref self, *u8 src, int n) {
        if n <= 0 { return; }
        if self.end + n > self.cap {
            let have = self.end - self.start;
            if self.start > 0 && have > 0 { core.memmove(self.p, mem.offset(self.p, self.start), have); }
            self.start = 0;
            self.end = have;
            if have + n > self.cap {
                var c = self.cap * 2;
                if c < have + n { c = have + n; }
                if c < 4096 { c = 4096; }
                self.p = mem.realloc(self.p, c);
                self.cap = c;
            }
        }
        core.memcpy(mem.offset(self.p, self.end), src, n);
        self.end += n;
    }

    fn pushList(ref self, view List<u8> b) unsafe { ref self.push(dataOf(b), b.len()); }

    // consume drops n bytes from the front.
    fn consume(ref self, int n) {
        self.start += n;
        if self.start >= self.end {
            self.start = 0;
            self.end = 0;
        }
    }

    // takeInto moves up to max bytes from the front to dst and returns how
    // many.
    fn takeInto(ref self, ref List<u8> dst, int max) : int unsafe {
        let k = min(self.end - self.start, max);
        if k <= 0 { return 0; }
        appendRaw(ref dst, mem.offset(self.p, self.start), k);
        ref self.consume(k);
        k
    }

    fn clear(ref self) {
        self.start = 0;
        self.end = 0;
    }

    fn drop(ref self) unsafe {
        if !mem.isNull(self.p) { mem.free(self.p); }
    }

    fn clone(view self) : ByteQueue unsafe {
        var q = ByteQueue.new();
        ref q.push(mem.offset(self.p, self.start), self.end - self.start);
        q
    }
}

// appendRaw appends the n bytes at p to dst: one copy into a new list
// when dst is empty, else byte by byte.
fn appendRaw(ref List<u8> dst, *u8 p, int n) unsafe {
    if n <= 0 { return; }
    if dst.len() == 0 {
        dst = copyBytes(p, n);
        return;
    }
    ref dst.reserve(n);
    var i = 0;
    while i < n {
        ref dst.push(p[i]);
        i += 1;
    }
}
