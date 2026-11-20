// Inflate: the deflate decoder (RFC 1951).
//
// Huffman codes decode through tables: the low LIT_BITS (DIST_BITS) bits
// of the bit buffer index a primary table whose entry gives the symbol and
// its length directly, or points at a subtable for the rarer longer codes.
// The decoder is resumable: it stops when input or output runs out and
// carries on from the same place on the next call, which is what the
// streaming Inflater needs. One-shot decoding makes a single call.

const LIT_BITS = 10;
const DIST_BITS = 8;
const CL_BITS = 7;

// Table entries (u32): bits 0-7 the code length to consume, 8-11 the
// kind, 12-15 extra bits (or a subtable's index bits), 16-31 the value:
// a literal byte, a length or distance base, or a subtable's offset.
const K_LIT = 0;
const K_BASE = 1;
const K_END = 2;
const K_SUB = 3;
const K_BAD = 4;

const PH_HEADER = 0;
const PH_STORED = 1;
const PH_HUFF = 2;
const PH_DONE = 3;

// What run stopped for.
const ST_DONE = 0;
const ST_INPUT = 1;
const ST_OUTPUT = 2;

// A unit (a match) writes at most 258 bytes, plus 8 the fast copy may
// write past its end.
const OUT_MARGIN = 266;

fn entry(int len, int kind, int extra, int value) : u32 { u32((value << 16) | (extra << 12) | (kind << 8) | len) }

// symbolEntry is the entry template (without its length) of symbol s:
// mode 0 literal/length, 1 distance, 2 code length.
fn symbolEntry(*Codes t, int mode, int s) : u32 unsafe {
    if mode == 0 {
        if s < 256 { return entry(0, K_LIT, 0, s); }
        if s == 256 { return entry(0, K_END, 0, 0); }
        if s > 285 { return entry(0, K_BAD, 0, 0); }
        return entry(0, K_BASE, int(t[0].lenExtra[s - 257]), int(t[0].lenBase[s - 257]));
    }
    if mode == 1 {
        if s >= 30 { return entry(0, K_BAD, 0, 0); }
        return entry(0, K_BASE, int(t[0].distExtra[s]), int(t[0].distBase[s]));
    }
    entry(0, K_LIT, 0, s)
}

// buildTable fills table with the decoder for the code lengths lens[0..n),
// indexed by `bits` bits at first. It reports whether the lengths form a
// usable code: not over-subscribed, and complete unless there is a single
// code of length 1 (allowed, as zlib allows it) or no code at all.
fn buildTable(ref List<u32> table, *u8 lens, int n, int bits, int mode) : bool unsafe {
    let t = codes();
    var [16]int count;
    for l in 0..16 { count[l] = 0; }
    for s in 0..n { count[int(lens[s])] += 1; }
    count[0] = 0;
    var left = 1;
    var maxLen = 0;
    for l in 1..16 {
        left = (left << 1) - count[l];
        if left < 0 { return false; }
        if count[l] > 0 { maxLen = l; }
    }
    if left > 0 && maxLen > 1 { return false; }
    var [16]int next;
    next[0] = 0;
    var code = 0;
    for l in 1..16 {
        code = (code + count[l - 1]) << 1;
        next[l] = code;
    }
    let size = 1 << bits;
    let sub = maxLen > bits ? maxLen - bits : 0;
    ref table.clear();
    let bad = entry(0, K_BAD, 0, 0);
    for i in 0..size { ref table.push(bad); }
    for s in 0..n {
        let len = int(lens[s]);
        if len == 0 { continue; }
        let c = next[len];
        next[len] = c + 1;
        // codes are sent most significant bit first: index by the reversal
        var rev = 0;
        for k in 0..len { rev |= ((c >> k) & 1) << (len - 1 - k); }
        let e = symbolEntry(t, mode, s) | u32(len);
        if len <= bits {
            var i = rev;
            while i < size {
                table[i] = e;
                i += 1 << len;
            }
        } else {
            let prefix = rev & (size - 1);
            var link = table[prefix];
            if int((link >> 8) & 15) != K_SUB {
                link = entry(0, K_SUB, sub, table.len);
                table[prefix] = link;
                for i in 0..(1 << sub) { ref table.push(bad); }
            }
            let base = int(link >> 16);
            var i = rev >> bits;
            while i < (1 << sub) {
                table[base + i] = e;
                i += 1 << (len - bits);
            }
        }
    }
    true
}

// Bits is the decoder's input: a bit buffer over src[0..n), filled with
// zero bytes past n. Whether real input ran out shows in overrun(), checked
// once a whole unit is decoded.
struct Bits {
    *u8 src;
    int n;
    int pos;
    u64 buf;
    int count;
}

impl Bits {
    fn fill(ref self) unsafe {
        if self.pos + 8 <= self.n {
            self.buf |= load64le(self.src, self.pos) << u64(self.count);
            self.pos += (63 - self.count) >> 3;
            self.count |= 56;
            return;
        }
        while self.count <= 56 {
            if self.pos < self.n { self.buf |= u64(self.src[self.pos]) << u64(self.count); }
            self.pos += 1;
            self.count += 8;
        }
    }

    fn need(ref self, int k) { if self.count < k { ref self.fill(); } }

    fn take(ref self, int k) : int {
        ref self.need(k);
        let v = int(self.buf & ((u64(1) << u64(k)) - 1));
        self.buf = self.buf >> u64(k);
        self.count -= k;
        v
    }

    fn overrun(view self) : bool { self.pos * 8 - self.count > self.n * 8 }

    // unload gives whole bytes in the buffer back to the input, keeping
    // only the 0-7 bits of a partial byte.
    fn unload(ref self) {
        self.pos -= self.count >> 3;
        self.count &= 7;
        self.buf &= (u64(1) << u64(self.count)) - 1;
    }
}

// Inflate is the decoder's state between calls.
struct Inflate {
    priv int phase = PH_HEADER;
    priv bool last = false;
    priv int stored = 0;
    priv u64 bits = 0;          // 0-7 bits left over from the previous call
    priv int nbits = 0;
    priv bool fixed = false;
    priv bool fixedBuilt = false;
    priv List<u32> lit = List<u32>();
    priv List<u32> dist = List<u32>();
    priv List<u32> fixedLit = List<u32>();
    priv List<u32> fixedDist = List<u32>();
    priv List<u32> clTable = List<u32>();
}

impl Inflate {
    fn new() : Inflate { Inflate { } }

    fn done(view self) : bool { self.phase == PH_DONE }

    fn reset(ref self) {
        self.phase = PH_HEADER;
        self.last = false;
        self.stored = 0;
        self.bits = 0;
        self.nbits = 0;
    }

    priv fn buildFixed(ref self) unsafe {
        var [320]u8 lens;
        for i in 0..288 { lens[i] = i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8; }
        buildTable(ref self.fixedLit, mem.cast<u8>(mem.addr(lens)), 288, LIT_BITS, 0);
        // 32 codes of 5 bits; 30 and 31 never occur
        for i in 0..32 { lens[i] = 5; }
        buildTable(ref self.fixedDist, mem.cast<u8>(mem.addr(lens)), 32, DIST_BITS, 1);
        self.fixedBuilt = true;
    }

    // readDynamic reads a dynamic block's code lengths and builds its
    // tables. A false result with r overrun means the input ran out.
    priv fn readDynamic(ref self, ref Bits r) : bool unsafe {
        let hlit = ref r.take(5) + 257;
        let hdist = ref r.take(5) + 1;
        let hclen = ref r.take(4) + 4;
        if hlit > 286 || hdist > 30 { return false; }
        var [19]u8 cl;
        for i in 0..19 { cl[i] = 0; }
        for i in 0..hclen {
            let k = i == 0 ? 16 : i == 1 ? 17 : i == 2 ? 18 : i == 3 ? 0 : i % 2 == 0 ? 8 + (i - 4) / 2 : 7 - (i - 5) / 2;
            cl[k] = u8(ref r.take(3));
        }
        if r.overrun() { return false; }
        if !buildTable(ref self.clTable, mem.cast<u8>(mem.addr(cl)), 19, CL_BITS, 2) { return false; }
        let ct = self.clTable.asSlice().data();
        var [320]u8 lens;
        let total = hlit + hdist;
        var i = 0;
        while i < total {
            ref r.need(16);
            let e = ct[int(r.buf & 127)];
            if int((e >> 8) & 15) == K_BAD { return false; }
            let l = int(e & 255);
            r.buf = r.buf >> u64(l);
            r.count -= l;
            let sym = int(e >> 16);
            if sym < 16 {
                lens[i] = u8(sym);
                i += 1;
                continue;
            }
            var rep = 0;
            var u8 v = 0;
            if sym == 16 {
                if i == 0 { return false; }
                v = lens[i - 1];
                rep = 3 + ref r.take(2);
            } else if sym == 17 {
                rep = 3 + ref r.take(3);
            } else {
                rep = 11 + ref r.take(7);
            }
            if i + rep > total { return false; }
            for k in 0..rep { lens[i + k] = v; }
            i += rep;
            if r.overrun() { return false; }
        }
        if r.overrun() { return false; }
        let lp = mem.cast<u8>(mem.addr(lens));
        if lens[256] == 0 { return false; }
        if !buildTable(ref self.lit, lp, hlit, LIT_BITS, 0) { return false; }
        if !buildTable(ref self.dist, mem.offset(lp, hlit), hdist, DIST_BITS, 1) { return false; }
        true
    }

    // run decodes src[pos..n) into dst[out..cap), advancing pos and out.
    // final says no input follows src[n). It returns ST_DONE at the end of
    // the last block (pos is then just past it, byte aligned), ST_INPUT
    // when it needs more input and ST_OUTPUT when it needs more room. dst
    // holds the previous output (up to 32 KiB of it is enough) before out.
    fn run(ref self, *u8 src, ref int pos, int n, bool final, *u8 dst, ref int out, int cap) : int ! DecodeError unsafe {
        var r = Bits { src: src, n: n, pos: pos, buf: self.bits, count: self.nbits };
        var o = out;
        var status = ST_DONE;
        loop {
            if self.phase == PH_DONE {
                status = ST_DONE;
                break;
            }
            if self.phase == PH_HEADER {
                let savePos = r.pos;
                let saveBuf = r.buf;
                let saveCount = r.count;
                let hdr = ref r.take(3);
                let kind = hdr >> 1;
                var ok = true;
                if kind == 0 {
                    ref r.take(r.count & 7);
                    let len = ref r.take(16);
                    let nlen = ref r.take(16);
                    if !r.overrun() {
                        if len != (~nlen & 0xFFFF) { return DecodeError.BadData; }
                        ref r.unload();
                        self.stored = len;
                    }
                } else if kind == 1 {
                    if !self.fixedBuilt { ref self.buildFixed(); }
                    self.fixed = true;
                } else if kind == 2 {
                    ok = ref self.readDynamic(ref r);
                    self.fixed = false;
                } else {
                    ok = false;
                }
                if r.overrun() {
                    r.pos = savePos;
                    r.buf = saveBuf;
                    r.count = saveCount;
                    if final { return DecodeError.TooShort; }
                    status = ST_INPUT;
                    break;
                }
                if !ok { return DecodeError.BadData; }
                self.last = (hdr & 1) != 0;
                self.phase = kind == 0 ? PH_STORED : PH_HUFF;
                continue;
            }
            if self.phase == PH_STORED {
                // the bit buffer was unloaded at the header: copy straight from src
                if self.stored == 0 {
                    self.phase = self.last ? PH_DONE : PH_HEADER;
                    continue;
                }
                if r.pos >= n {
                    if final { return DecodeError.TooShort; }
                    status = ST_INPUT;
                    break;
                }
                if o >= cap {
                    status = ST_OUTPUT;
                    break;
                }
                var k = self.stored;
                if k > n - r.pos { k = n - r.pos; }
                if k > cap - o { k = cap - o; }
                mem.copy(mem.offset(dst, o), mem.offset(src, r.pos), k);
                r.pos += k;
                o += k;
                self.stored -= k;
                continue;
            }
            // PH_HUFF
            let lt = self.fixed ? self.fixedLit.asSlice().data() : self.lit.asSlice().data();
            let dt = self.fixed ? self.fixedDist.asSlice().data() : self.dist.asSlice().data();
            // fast loop: 8 bytes of input and a full match of room assured,
            // so no unit can overrun and one fill covers it (at most 48 bits)
            var endBlock = false;
            while r.pos + 8 <= n && cap - o >= OUT_MARGIN {
                r.buf |= load64le(src, r.pos) << u64(r.count);
                r.pos += (63 - r.count) >> 3;
                r.count |= 56;
                var e = lt[int(r.buf & 1023)];
                if int(e & 0xF00) == 0 {
                    // a literal; often another follows in the same bits
                    let l = int(e & 255);
                    r.buf = r.buf >> u64(l);
                    r.count -= l;
                    dst[o] = u8.wrap(e >> 16);
                    o += 1;
                    e = lt[int(r.buf & 1023)];
                    if int(e & 0xF00) != 0 || r.count < 15 { continue; }
                    let l2 = int(e & 255);
                    r.buf = r.buf >> u64(l2);
                    r.count -= l2;
                    dst[o] = u8.wrap(e >> 16);
                    o += 1;
                    continue;
                }
                var kind = int((e >> 8) & 15);
                if kind == K_SUB {
                    e = lt[int(e >> 16) + int((r.buf >> 10) & ((u64(1) << u64((e >> 12) & 15)) - 1))];
                    kind = int((e >> 8) & 15);
                    if kind == K_LIT {
                        let l = int(e & 255);
                        r.buf = r.buf >> u64(l);
                        r.count -= l;
                        dst[o] = u8.wrap(e >> 16);
                        o += 1;
                        continue;
                    }
                }
                if kind == K_END {
                    let l = int(e & 255);
                    r.buf = r.buf >> u64(l);
                    r.count -= l;
                    endBlock = true;
                    break;
                }
                if kind == K_BAD { return DecodeError.BadData; }
                // a length, then a distance
                let l = int(e & 255);
                r.buf = r.buf >> u64(l);
                r.count -= l;
                let ex = int((e >> 12) & 15);
                let len = int(e >> 16) + int(r.buf & ((u64(1) << u64(ex)) - 1));
                r.buf = r.buf >> u64(ex);
                r.count -= ex;
                var d = dt[int(r.buf & 255)];
                if int((d >> 8) & 15) == K_SUB {
                    d = dt[int(d >> 16) + int((r.buf >> 8) & ((u64(1) << u64((d >> 12) & 15)) - 1))];
                }
                if int((d >> 8) & 15) != K_BASE { return DecodeError.BadData; }
                let dl = int(d & 255);
                r.buf = r.buf >> u64(dl);
                r.count -= dl;
                let dex = int((d >> 12) & 15);
                let dist = int(d >> 16) + int(r.buf & ((u64(1) << u64(dex)) - 1));
                r.buf = r.buf >> u64(dex);
                r.count -= dex;
                if dist > o { return DecodeError.BadData; }
                copyMatch(dst, o, dist, len);
                o += len;
            }
            if endBlock {
                self.phase = self.last ? PH_DONE : PH_HEADER;
                continue;
            }
            // slow loop: one unit at a time, rolled back if input runs out
            loop {
                if cap - o < OUT_MARGIN {
                    status = ST_OUTPUT;
                    break;
                }
                let savePos = r.pos;
                let saveBuf = r.buf;
                let saveCount = r.count;
                ref r.fill();
                var e = lt[int(r.buf & 1023)];
                if int((e >> 8) & 15) == K_SUB {
                    e = lt[int(e >> 16) + int((r.buf >> 10) & ((u64(1) << u64((e >> 12) & 15)) - 1))];
                }
                let kind = int((e >> 8) & 15);
                let l = int(e & 255);
                r.buf = r.buf >> u64(l);
                r.count -= l;
                var len = 0;
                var dist = 0;
                if kind == K_BASE {
                    let ex = int((e >> 12) & 15);
                    len = int(e >> 16) + int(r.buf & ((u64(1) << u64(ex)) - 1));
                    r.buf = r.buf >> u64(ex);
                    r.count -= ex;
                    var d = dt[int(r.buf & 255)];
                    if int((d >> 8) & 15) == K_SUB {
                        d = dt[int(d >> 16) + int((r.buf >> 8) & ((u64(1) << u64((d >> 12) & 15)) - 1))];
                    }
                    if int((d >> 8) & 15) == K_BASE {
                        let dl = int(d & 255);
                        r.buf = r.buf >> u64(dl);
                        r.count -= dl;
                        let dex = int((d >> 12) & 15);
                        dist = int(d >> 16) + int(r.buf & ((u64(1) << u64(dex)) - 1));
                        r.buf = r.buf >> u64(dex);
                        r.count -= dex;
                    }
                }
                if r.overrun() {
                    r.pos = savePos;
                    r.buf = saveBuf;
                    r.count = saveCount;
                    if final { return DecodeError.TooShort; }
                    status = ST_INPUT;
                    break;
                }
                if kind == K_LIT {
                    dst[o] = u8.wrap(e >> 16);
                    o += 1;
                } else if kind == K_END {
                    self.phase = self.last ? PH_DONE : PH_HEADER;
                    break;
                } else if kind == K_BASE {
                    if dist == 0 || dist > o { return DecodeError.BadData; }
                    copyMatch(dst, o, dist, len);
                    o += len;
                } else {
                    return DecodeError.BadData;
                }
            }
            if self.phase == PH_HUFF { break; }
        }
        ref r.unload();
        if self.phase == PH_DONE {
            // the stream ends on a byte boundary: drop the partial byte
            r.buf = 0;
            r.count = 0;
        }
        pos = r.pos;
        out = o;
        self.bits = r.buf;
        self.nbits = r.count;
        status
    }
}

// copyMatch copies len bytes from dist back, overlapping as LZ77 needs.
// With dist >= 8 it moves 8 bytes at a time and may write up to 7 bytes
// past the end, which the caller leaves room for.
fn copyMatch(*u8 dst, int o, int dist, int len) unsafe {
    let s = o - dist;
    if dist >= 8 {
        var k = 0;
        while k < len {
            store64le(dst, o + k, load64le(dst, s + k));
            k += 8;
        }
    } else if dist == 1 {
        let b = dst[s];
        for k in 0..len { dst[o + k] = b; }
    } else {
        for k in 0..len { dst[o + k] = dst[s + k]; }
    }
}
