// Byte buffers and readers for TLS's wire structures: big-endian
// integers of 1 to 3 bytes and length-prefixed vectors.

// Buf is a growable byte buffer that copies with memcpy (List<u8> pushes
// byte by byte). Copies of a Buf are deep, like a List's.
struct Buf {
    priv *u8 p;
    priv int n;
    priv int cap;

    fn new() : Buf { Buf { p: mem.null<u8>(), n: 0, cap: 0 } }

    fn withCapacity(int c) : Buf {
        var b = Buf.new();
        ref b.reserve(c);
        b
    }

    fn len(view self) : int { self.n }
    fn isEmpty(view self) : bool { self.n == 0 }

    // data is the address of the bytes, valid until the buffer grows.
    unsafe fn data(view self) : *u8 { self.p }

    fn at(view self, int i) : u8 unsafe { self.p[core.checkIndex(i, self.n)] }

    fn reserve(ref self, int extra) unsafe {
        let need = self.n + extra;
        if need <= self.cap { return; }
        var c = self.cap * 2;
        if c < 256 { c = 256; }
        if c < need { c = need; }
        self.p = core.realloc(self.p, c);
        self.cap = c;
    }

    // grow makes room for k more bytes and returns their address; the
    // caller fills them.
    unsafe fn grow(ref self, int k) : *u8 {
        ref self.reserve(k);
        let at = mem.offset(self.p, self.n);
        self.n += k;
        at
    }

    fn put8(ref self, int v) unsafe {
        ref self.reserve(1);
        self.p[self.n] = u8.wrap(v);
        self.n += 1;
    }

    fn put16(ref self, int v) unsafe {
        let q = ref self.grow(2);
        q[0] = u8.wrap(v >> 8);
        q[1] = u8.wrap(v);
    }

    fn put24(ref self, int v) unsafe {
        let q = ref self.grow(3);
        q[0] = u8.wrap(v >> 16);
        q[1] = u8.wrap(v >> 8);
        q[2] = u8.wrap(v);
    }

    // spare makes room for k more bytes and returns their address without
    // counting them; commit then counts the ones that were filled.
    unsafe fn spare(ref self, int k) : *u8 {
        ref self.reserve(k);
        mem.offset(self.p, self.n)
    }

    fn commit(ref self, int k) { self.n += k; }

    fn room(view self) : int { self.cap - self.n }

    unsafe fn raw(ref self, *u8 src, int k) {
        if k <= 0 { return; }
        let q = ref self.grow(k);
        core.memcpy(q, src, k);
    }

    fn bytes(ref self, view List<u8> b) unsafe { ref self.raw(b.asSlice().data(), b.len()); }

    fn buf(ref self, view Buf b) unsafe { ref self.raw(b.p, b.n); }

    // vec8, vec16 and vec24 write b with a 1, 2 or 3-byte length.
    fn vec8(ref self, view List<u8> b) {
        ref self.put8(b.len());
        ref self.bytes(b);
    }

    fn vec16(ref self, view List<u8> b) {
        ref self.put16(b.len());
        ref self.bytes(b);
    }

    fn vec24(ref self, view List<u8> b) {
        ref self.put24(b.len());
        ref self.bytes(b);
    }

    // open16 and open24 start a vector whose length is filled in by
    // close16 or close24 from the position open returned.
    fn open16(ref self) : int {
        ref self.put16(0);
        self.n
    }

    fn close16(ref self, int at) unsafe {
        let len = self.n - at;
        self.p[at - 2] = u8.wrap(len >> 8);
        self.p[at - 1] = u8.wrap(len);
    }

    fn open24(ref self) : int {
        ref self.put24(0);
        self.n
    }

    fn close24(ref self, int at) unsafe {
        let len = self.n - at;
        self.p[at - 3] = u8.wrap(len >> 16);
        self.p[at - 2] = u8.wrap(len >> 8);
        self.p[at - 1] = u8.wrap(len);
    }

    fn open8(ref self) : int {
        ref self.put8(0);
        self.n
    }

    fn close8(ref self, int at) unsafe { self.p[at - 1] = u8.wrap(self.n - at); }

    fn clear(ref self) { self.n = 0; }

    fn truncate(ref self, int k) { if k < self.n { self.n = k; } }

    // consume drops the first k bytes, moving the rest to the front.
    fn consume(ref self, int k) unsafe {
        if k >= self.n {
            self.n = 0;
            return;
        }
        core.memmove(self.p, mem.offset(self.p, k), self.n - k);
        self.n -= k;
    }

    // list is a copy of bytes [a, b) as a List.
    fn list(view self, int a, int b) : List<u8> unsafe { Slice<u8>.fromRaw(mem.offset(self.p, a), b - a).toList() }

    fn toList(view self) : List<u8> { self.list(0, self.n) }

    // wipe zeroes the bytes (for secrets) and empties the buffer.
    fn wipe(ref self) unsafe {
        if self.cap > 0 { core.memset(self.p, 0, self.cap); }
        self.n = 0;
    }

    fn clone(view self) : Buf unsafe {
        var b = Buf.withCapacity(self.n);
        ref b.raw(self.p, self.n);
        b
    }

    fn drop(ref self) unsafe { if !mem.isNull(self.p) { core.free(self.p); } }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("Buf({self.n})"); }
}

// Rd reads TLS structures from bytes that outlive it. Reading past the
// end yields zeros and sets bad, which the caller checks once at the end
// (a decode_error).
struct Rd {
    *u8 p;
    int pos;
    int end;
    bool bad = false;

    unsafe fn of(*u8 p, int n) : Rd { Rd { p: p, pos: 0, end: n } }

    // over reads a List's bytes; the list must not change while read.
    fn over(view List<u8> b) : Rd unsafe { Rd { p: b.asSlice().data(), pos: 0, end: b.len() } }

    fn left(view self) : int { self.end - self.pos }
    fn isEmpty(view self) : bool { self.pos >= self.end }

    fn get8(ref self) : int unsafe {
        if self.pos + 1 > self.end {
            self.bad = true;
            self.pos = self.end;
            return 0;
        }
        let v = int(self.p[self.pos]);
        self.pos += 1;
        v
    }

    fn get16(ref self) : int unsafe {
        if self.pos + 2 > self.end {
            self.bad = true;
            self.pos = self.end;
            return 0;
        }
        let v = (int(self.p[self.pos]) << 8) | int(self.p[self.pos + 1]);
        self.pos += 2;
        v
    }

    fn get24(ref self) : int unsafe {
        if self.pos + 3 > self.end {
            self.bad = true;
            self.pos = self.end;
            return 0;
        }
        let v = (int(self.p[self.pos]) << 16) | (int(self.p[self.pos + 1]) << 8) | int(self.p[self.pos + 2]);
        self.pos += 3;
        v
    }

    // bytes reads k bytes as a List.
    fn bytes(ref self, int k) : List<u8> unsafe {
        if k < 0 || self.pos + k > self.end {
            self.bad = true;
            self.pos = self.end;
            return List<u8>();
        }
        let out = Slice<u8>.fromRaw(mem.offset(self.p, self.pos), k).toList();
        self.pos += k;
        out
    }

    // sub reads k bytes as a nested reader.
    fn sub(ref self, int k) : Rd unsafe {
        if k < 0 || self.pos + k > self.end {
            self.bad = true;
            self.pos = self.end;
            return Rd { p: self.p, pos: 0, end: 0, bad: true };
        }
        let r = Rd { p: mem.offset(self.p, self.pos), pos: 0, end: k };
        self.pos += k;
        r
    }

    fn vec8(ref self) : List<u8> { let k = ref self.get8(); ref self.bytes(k) }
    fn vec16(ref self) : List<u8> { let k = ref self.get16(); ref self.bytes(k) }
    fn vec24(ref self) : List<u8> { let k = ref self.get24(); ref self.bytes(k) }

    fn sub8(ref self) : Rd { let k = ref self.get8(); ref self.sub(k) }
    fn sub16(ref self) : Rd { let k = ref self.get16(); ref self.sub(k) }
    fn sub24(ref self) : Rd { let k = ref self.get24(); ref self.sub(k) }

    fn skip(ref self, int k) {
        if k < 0 || self.pos + k > self.end {
            self.bad = true;
            self.pos = self.end;
            return;
        }
        self.pos += k;
    }

    // done is true when everything was read and nothing ran short.
    fn done(view self) : bool { !self.bad && self.pos == self.end }
}

// listOf copies n bytes at p.
fn listOf(*u8 p, int n) : List<u8> unsafe { Slice<u8>.fromRaw(p, n).toList() }

fn zeros(int n) : List<u8> {
    var out = List<u8>.withCapacity(n);
    for i in 0..n { ref out.push(0); }
    out
}

fn concat(view List<u8> a, view List<u8> b) : List<u8> {
    var out = List<u8>.withCapacity(a.len() + b.len());
    ref out.append(a);
    ref out.append(b);
    out
}

fn sameBytes(view List<u8> a, view List<u8> b) : bool unsafe {
    if a.len() != b.len() { return false; }
    a.len() == 0 || core.memcmp(a.asSlice().data(), b.asSlice().data(), a.len()) == 0
}
