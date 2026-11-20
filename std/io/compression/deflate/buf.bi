// Buf: a byte buffer the coders write into through a raw pointer, growing
// it themselves, and hand over as a List without a copy.

struct Buf {
    priv *u8 p;
    priv int n;
    priv int cap;
}

impl Buf {
    fn new() : Buf { Buf { p: mem.null<u8>(), n: 0, cap: 0 } }

    fn withCapacity(int cap) : Buf {
        var b = Buf.new();
        ref b.reserve(cap);
        b
    }

    fn len(view self) : int { self.n }
    fn data(view self) : *u8 { self.p }
    fn setLen(ref self, int n) { self.n = n; }

    // reserve makes room for extra more bytes after len.
    fn reserve(ref self, int extra) unsafe {
        let need = self.n + extra;
        if need <= self.cap { return; }
        var c = self.cap * 2;
        if c < 64 { c = 64; }
        if c < need { c = need; }
        self.p = mem.realloc(self.p, c);
        self.cap = c;
    }

    fn room(view self) : int { self.cap - self.n }

    fn push(ref self, u8 b) unsafe {
        if self.n == self.cap { ref self.reserve(1); }
        self.p[self.n] = b;
        self.n += 1;
    }

    fn write(ref self, *u8 src, int k) unsafe {
        if k <= 0 { return; }
        ref self.reserve(k);
        mem.copy(mem.offset(self.p, self.n), src, k);
        self.n += k;
    }

    fn writeList(ref self, view List<u8> xs) unsafe { ref self.write(xs.asSlice().data(), xs.len); }

    fn put32le(ref self, u32 v) {
        ref self.push(u8.wrap(v));
        ref self.push(u8.wrap(v >> 8));
        ref self.push(u8.wrap(v >> 16));
        ref self.push(u8.wrap(v >> 24));
    }

    fn put32be(ref self, u32 v) {
        ref self.push(u8.wrap(v >> 24));
        ref self.push(u8.wrap(v >> 16));
        ref self.push(u8.wrap(v >> 8));
        ref self.push(u8.wrap(v));
    }

    // discard drops the first k bytes, moving the rest down.
    fn discard(ref self, int k) unsafe {
        if k <= 0 { return; }
        mem.move(self.p, mem.offset(self.p, k), self.n - k);
        self.n -= k;
    }

    // take hands the contents over as a List and leaves the buffer empty.
    fn take(ref self) : List<u8> unsafe {
        if self.n == 0 { return List<u8>(); }
        let l = List<u8>.fromRaw(self.p, self.n, self.cap);
        self.p = mem.null<u8>();
        self.n = 0;
        self.cap = 0;
        l
    }

    // copyRange copies bytes [from, to) into a new List.
    fn copyRange(view self, int from, int to) : List<u8> unsafe {
        var b = Buf.withCapacity(to - from);
        ref b.write(mem.offset(self.p, from), to - from);
        ref b.take()
    }

    fn drop(ref self) unsafe {
        if !mem.isNull(self.p) { mem.free(self.p); }
    }

    fn clone(view self) : Buf unsafe {
        var b = Buf.withCapacity(self.n);
        ref b.write(self.p, self.n);
        b
    }
}

// Code tables shared by both directions, built once on first use: for
// each length and distance code its base and extra-bit count, and for each
// length and distance the code that carries it.
struct Codes {
    [29]u16 lenBase;
    [29]u8 lenExtra;
    [30]u16 distBase;
    [30]u8 distExtra;
    [256]u8 lenCode;     // by length - 3
    [512]u8 distCode;    // by distance - 1 below 256, else 256 + ((distance - 1) >> 7)
}

fn codes() : *Codes unsafe {
    let t = core.static<Codes>("deflate.codes");
    let ready = mem.cast<int>(core.static<[1]int>("deflate.codesReady"));
    if core.atomicLoad(ready) != 0 { return t; }
    for i in 0..29 {
        if i < 8 {
            t[0].lenBase[i] = u16(i + 3);
            t[0].lenExtra[i] = 0;
        } else if i == 28 {
            t[0].lenBase[i] = 258;
            t[0].lenExtra[i] = 0;
        } else {
            let e = i / 4 - 1;
            t[0].lenBase[i] = u16(((4 | (i & 3)) << e) + 3);
            t[0].lenExtra[i] = u8(e);
        }
    }
    for i in 0..30 {
        if i < 4 {
            t[0].distBase[i] = u16(i + 1);
            t[0].distExtra[i] = 0;
        } else {
            let e = i / 2 - 1;
            t[0].distBase[i] = u16(((2 | (i & 1)) << e) + 1);
            t[0].distExtra[i] = u8(e);
        }
    }
    // length 258 has its own code (28), not 27 with extra bits 31
    for c in 0..28 {
        let base = int(t[0].lenBase[c]);
        for k in 0..(1 << int(t[0].lenExtra[c])) {
            if base + k - 3 < 255 { t[0].lenCode[base + k - 3] = u8(c); }
        }
    }
    t[0].lenCode[255] = 28;
    for c in 0..30 {
        let base = int(t[0].distBase[c]);
        for k in 0..(1 << int(t[0].distExtra[c])) {
            let d = base + k - 1;
            if d < 256 { t[0].distCode[d] = u8(c); } else { t[0].distCode[256 + (d >> 7)] = u8(c); }
        }
    }
    core.atomicStore(ready, 1);
    t
}

fn distCodeOf(*Codes t, int dist) : int unsafe {
    let d = dist - 1;
    d < 256 ? int(t[0].distCode[d]) : int(t[0].distCode[256 + (d >> 7)])
}
