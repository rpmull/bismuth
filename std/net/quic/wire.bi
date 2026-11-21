// QUIC's wire primitives (RFC 9000 16, 12.3): variable-length integers,
// a byte queue for stream data, and sets of integer ranges (received
// packet numbers, acknowledged and lost stream bytes).

const VARINT_MAX = 4611686018427387903;   // 2^62 - 1

// varintLen is the encoded size of v: 1, 2, 4 or 8 bytes.
fn varintLen(int v) : int {
    if v < 64 { return 1; }
    if v < 16384 { return 2; }
    if v < 1073741824 { return 4; }
    8
}

// putVarint appends v in its shortest form.
fn putVarint(ref tls.Buf b, int v) unsafe {
    if v < 64 {
        ref b.put8(v);
        return;
    }
    if v < 16384 {
        ref b.put16(0x4000 | v);
        return;
    }
    if v < 1073741824 {
        let q = ref b.grow(4);
        q[0] = u8.wrap(0x80 | (v >> 24));
        q[1] = u8.wrap(v >> 16);
        q[2] = u8.wrap(v >> 8);
        q[3] = u8.wrap(v);
        return;
    }
    let q = ref b.grow(8);
    q[0] = u8.wrap(0xc0 | (v >> 56));
    for i in 1..8 { q[i] = u8.wrap(v >> (56 - 8 * i)); }
}

// putVarint2 appends v (below 16384) in two bytes, for lengths filled in
// later.
fn putVarint2(ref tls.Buf b, int v) { ref b.put16(0x4000 | v); }

// writeVarint writes v at p in exactly n bytes (n of 1, 2, 4 or 8).
fn writeVarint(*u8 p, int v, int n) unsafe {
    let tag = n == 1 ? 0 : (n == 2 ? 0x40 : (n == 4 ? 0x80 : 0xc0));
    p[0] = u8.wrap(tag | (v >> (8 * (n - 1))));
    for i in 1..n { p[i] = u8.wrap(v >> (8 * (n - 1 - i))); }
}

// getVarint reads a variable-length integer; past the end it sets r.bad
// and yields 0.
fn getVarint(ref tls.Rd r) : int unsafe {
    if r.pos >= r.end {
        r.bad = true;
        return 0;
    }
    let first = int(r.p[r.pos]);
    let n = 1 << (first >> 6);
    if r.pos + n > r.end {
        r.bad = true;
        r.pos = r.end;
        return 0;
    }
    var v = first & 0x3f;
    for i in 1..n { v = (v << 8) | int(r.p[r.pos + i]); }
    r.pos += n;
    v
}

fn get32(ref tls.Rd r) : int {
    let hi = ref r.get16();
    let lo = ref r.get16();
    (hi << 16) | lo
}

// ---------------------------------------------------------------- ByteQueue

// ByteQueue is a FIFO of bytes: appended at the back, consumed from the
// front without moving the rest each time (the front is compacted once it
// is most of the buffer). Copies are deep.
struct ByteQueue {
    priv *u8 p;
    priv int head;
    priv int tail;
    priv int cap;

    fn new() : ByteQueue { ByteQueue { p: mem.null<u8>(), head: 0, tail: 0, cap: 0 } }

    fn len(view self) : int { self.tail - self.head }
    fn isEmpty(view self) : bool { self.tail == self.head }

    // at is the address of byte i from the front, valid until the next
    // append.
    unsafe fn at(view self, int i) : *u8 { mem.offset(self.p, self.head + i) }

    fn push(ref self, *u8 src, int n) unsafe {
        if n <= 0 { return; }
        if self.tail + n > self.cap {
            let live = self.tail - self.head;
            if self.head > 0 && live + n <= self.cap && self.head >= live {
                core.memmove(self.p, mem.offset(self.p, self.head), live);
            } else {
                var c = self.cap * 2;
                if c < 4096 { c = 4096; }
                while c < live + n { c *= 2; }
                let q = core.malloc(c);
                if live > 0 { core.memcpy(q, mem.offset(self.p, self.head), live); }
                if !mem.isNull(self.p) { core.free(self.p); }
                self.p = q;
                self.cap = c;
            }
            self.head = 0;
            self.tail = live;
        }
        core.memcpy(mem.offset(self.p, self.tail), src, n);
        self.tail += n;
    }

    fn pushList(ref self, view List<u8> b) unsafe { ref self.push(b.asSlice().data(), b.len()); }

    // consume drops the first k bytes.
    fn consume(ref self, int k) {
        self.head += min(k, self.tail - self.head);
        if self.head == self.tail {
            self.head = 0;
            self.tail = 0;
        }
    }

    // copyOut copies n bytes from position i to dst.
    unsafe fn copyOut(view self, int i, *u8 dst, int n) { core.memcpy(dst, mem.offset(self.p, self.head + i), n); }

    fn list(view self, int i, int n) : List<u8> unsafe { Slice<u8>.fromRaw(mem.offset(self.p, self.head + i), n).toList() }

    fn clear(ref self) {
        self.head = 0;
        self.tail = 0;
    }

    fn clone(view self) : ByteQueue unsafe {
        var q = ByteQueue.new();
        ref q.push(mem.offset(self.p, self.head), self.tail - self.head);
        q
    }

    fn drop(ref self) unsafe { if !mem.isNull(self.p) { core.free(self.p); } }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("ByteQueue({self.len()})"); }
}

// ---------------------------------------------------------------- Ranges

// Ranges is a set of integers kept as sorted, disjoint, non-adjacent
// half-open intervals [lo, hi): v holds lo0, hi0, lo1, hi1, ...
struct Ranges {
    List<int> v = List<int>();

    fn new() : Ranges { Ranges { v: List<int>() } }

    fn isEmpty(view self) : bool { self.v.len() == 0 }
    fn count(view self) : int { self.v.len() / 2 }
    fn lo(view self, int i) : int { self.v[2 * i] }
    fn hi(view self, int i) : int { self.v[2 * i + 1] }

    // min and max are the smallest member and one past the largest.
    fn min(view self) : int { self.v[0] }
    fn max(view self) : int { self.v[self.v.len() - 1] }

    fn contains(view self, int x) : bool {
        // most lookups are near the end
        var i = self.v.len() / 2 - 1;
        while i >= 0 {
            if x >= self.v[2 * i] { return x < self.v[2 * i + 1]; }
            i -= 1;
        }
        false
    }

    // add inserts [lo, hi).
    fn add(ref self, int lo, int hi) {
        if lo >= hi { return; }
        let n = self.v.len() / 2;
        // fast path: at or past the end
        if n == 0 || lo > self.v[2 * n - 1] {
            ref self.v.push(lo);
            ref self.v.push(hi);
            return;
        }
        if lo >= self.v[2 * n - 2] {
            if hi > self.v[2 * n - 1] { self.v[2 * n - 1] = hi; }
            return;
        }
        // the first interval that ends at or after lo
        var i = 0;
        while i < n && self.v[2 * i + 1] < lo { i += 1; }
        // the intervals [i, j) that overlap or touch [lo, hi)
        var j = i;
        var nlo = lo;
        var nhi = hi;
        while j < n && self.v[2 * j] <= hi {
            nlo = min(nlo, self.v[2 * j]);
            nhi = max(nhi, self.v[2 * j + 1]);
            j += 1;
        }
        if j == i {
            ref self.v.insert(2 * i, nhi);
            ref self.v.insert(2 * i, nlo);
            return;
        }
        self.v[2 * i] = nlo;
        self.v[2 * i + 1] = nhi;
        var k = j - 1;
        while k > i {
            ref self.v.remove(2 * k + 1);
            ref self.v.remove(2 * k);
            k -= 1;
        }
    }

    // remove takes [lo, hi) out.
    fn remove(ref self, int lo, int hi) {
        if lo >= hi { return; }
        var i = 0;
        while i < self.v.len() / 2 {
            let a = self.v[2 * i];
            let b = self.v[2 * i + 1];
            if b <= lo {
                i += 1;
                continue;
            }
            if a >= hi { return; }
            if a < lo && b > hi {
                self.v[2 * i + 1] = lo;
                ref self.v.insert(2 * i + 2, b);
                ref self.v.insert(2 * i + 2, hi);
                return;
            }
            if a < lo {
                self.v[2 * i + 1] = lo;
                i += 1;
            } else if b > hi {
                self.v[2 * i] = hi;
                return;
            } else {
                ref self.v.remove(2 * i + 1);
                ref self.v.remove(2 * i);
            }
        }
    }

    // removeBelow drops every member below x.
    fn removeBelow(ref self, int x) {
        while self.v.len() > 0 && self.v[1] <= x {
            ref self.v.remove(1);
            ref self.v.remove(0);
        }
        if self.v.len() > 0 && self.v[0] < x { self.v[0] = x; }
    }

    // dropOldest keeps at most n intervals, forgetting the lowest.
    fn dropOldest(ref self, int n) {
        while self.v.len() > 2 * n {
            ref self.v.remove(1);
            ref self.v.remove(0);
        }
    }

    fn clear(ref self) { ref self.v.clear(); }
}
