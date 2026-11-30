// QPACK (RFC 9204): header compression for HTTP/3. The encoder uses the
// static table and Huffman coding, never the dynamic table, so it needs
// nothing from the peer and never blocks a stream. The decoder reads
// all of QPACK: the static table, the dynamic table the peer's encoder
// stream builds (up to the capacity this side advertised; 0 by default),
// and Huffman-coded strings; it answers on the decoder stream with
// Section Acknowledgment and Insert Count Increment. A field section
// that refers to entries not yet received is an error (this side
// advertises no blocked streams).

// QpackError is a field section or encoder stream that cannot be decoded.
enum QpackError {
    Malformed(str what),
    Huffman,
    TooLarge,
}

const QPACK_DECOMPRESSION_FAILED = 0x200;
const QPACK_ENCODER_STREAM_ERROR = 0x201;
const QPACK_DECODER_STREAM_ERROR = 0x202;

// ---------------------------------------------------------------- Huffman

// HuffTable is the Huffman code arranged for canonical decoding: for
// each code length, its first code, how many codes have it and where
// their symbols start in syms.
struct HuffTable {
    int ready;
    [31]int first;
    [31]int count;
    [31]int start;
    [257]int syms;
    [257]u32 codes;
    [257]int lens;
}

fn huff() : *HuffTable unsafe {
    let t = core.static<HuffTable>("http3.huffman");
    if core.atomicLoad(mem.addr(t[0].ready)) == 1 { return t; }
    let codes = huffCodes();
    let lens = huffLens();
    for s in 0..257 {
        t[0].codes[s] = codes[s];
        t[0].lens[s] = int(lens[s]);
    }
    // the code is canonical: symbols by length, then value
    var k = 0;
    for len in 0..31 {
        t[0].start[len] = k;
        t[0].count[len] = 0;
        t[0].first[len] = 0;
        for s in 0..257 {
            if int(lens[s]) != len { continue; }
            if t[0].count[len] == 0 { t[0].first[len] = int(codes[s]); }
            t[0].syms[k] = s;
            t[0].count[len] += 1;
            k += 1;
        }
    }
    core.atomicStore(mem.addr(t[0].ready), 1);
    t
}

// huffmanLen is the Huffman-coded size of n bytes at p.
fn huffmanLen(*u8 p, int n) : int unsafe {
    let t = huff();
    var bits = 0;
    for i in 0..n { bits += t[0].lens[int(p[i])]; }
    (bits + 7) / 8
}

// huffmanEncode appends the Huffman coding of n bytes at p, padded with
// the most significant bits of EOS (ones).
fn huffmanEncode(ref tls.Buf out, *u8 p, int n) unsafe {
    let t = huff();
    var u64 acc = 0;
    var bits = 0;
    for i in 0..n {
        let s = int(p[i]);
        acc = (acc << u64(t[0].lens[s])) | u64(t[0].codes[s]);
        bits += t[0].lens[s];
        while bits >= 8 {
            bits -= 8;
            ref out.put8(int((acc >> u64(bits)) & 0xff));
        }
        acc = acc & ((u64(1) << u64(bits)) - 1);
    }
    if bits > 0 { ref out.put8(int(((acc << u64(8 - bits)) | (u64(0xff) >> u64(bits))) & 0xff)); }
}

// huffmanDecode decodes n Huffman-coded bytes at p.
fn huffmanDecode(*u8 p, int n) : str ! QpackError unsafe {
    let t = huff();
    var out = StrBuf.withCapacity(n + n / 2);
    var code = 0;
    var len = 0;
    for i in 0..n {
        let b = int(p[i]);
        var bit = 7;
        while bit >= 0 {
            code = (code << 1) | ((b >> bit) & 1);
            len += 1;
            bit -= 1;
            if len >= 5 {
                let off = code - t[0].first[len];
                if off >= 0 && off < t[0].count[len] {
                    let s = t[0].syms[t[0].start[len] + off];
                    if s == 256 { return QpackError.Huffman; }
                    ref out.writeByte(u8(s));
                    code = 0;
                    len = 0;
                } else if len >= 30 {
                    return QpackError.Huffman;
                }
            }
        }
    }
    // what is left must be padding: fewer than 8 bits, all ones
    if len > 7 || code != (1 << len) - 1 { return QpackError.Huffman; }
    ref out.take()
}

// ---------------------------------------------------------------- integers and strings

// putInt appends v as an integer with an n-bit prefix (RFC 7541 5.1);
// flags are the first byte's bits above the prefix.
fn putInt(ref tls.Buf b, int n, int flags, int v) {
    let max = (1 << n) - 1;
    if v < max {
        ref b.put8(flags | v);
        return;
    }
    ref b.put8(flags | max);
    var x = v - max;
    while x >= 128 {
        ref b.put8((x & 127) | 128);
        x = x >> 7;
    }
    ref b.put8(x);
}

// getInt reads an integer with an n-bit prefix from the first byte on.
fn getInt(ref tls.Rd r, int n) : int ! QpackError {
    let max = (1 << n) - 1;
    let first = ref r.get8();
    var v = first & max;
    if v < max { return v; }
    var shift = 0;
    loop {
        if r.isEmpty() { return QpackError.Malformed("a truncated integer"); }
        let b = ref r.get8();
        if shift > 56 { return QpackError.Malformed("an integer too large"); }
        let add = u64(b & 127) << u64(shift);
        if u64(v) > u64(int.max) - add { return QpackError.Malformed("an integer too large"); }
        v = int(u64(v) + add);
        shift += 7;
        if (b & 128) == 0 { return v; }
    }
}

// putString appends a string literal whose length has an n-bit prefix,
// the Huffman flag the bit above it; Huffman coding when it is shorter
// and huffman is on.
fn putString(ref tls.Buf b, int n, int flags, view str s, bool huffman) unsafe {
    let p = s.cstr();
    let hl = huffman ? huffmanLen(p, s.len) : s.len;
    if huffman && hl < s.len {
        putInt(ref b, n, flags | (1 << n), hl);
        huffmanEncode(ref b, p, s.len);
    } else {
        putInt(ref b, n, flags, s.len);
        ref b.raw(p, s.len);
    }
}

// getString reads a string literal with an n-bit length prefix.
fn getString(ref tls.Rd r, int n, int limit) : str ! QpackError unsafe {
    if r.isEmpty() { return QpackError.Malformed("a missing string"); }
    let h = (int(r.p[r.pos]) >> n) & 1;
    let len = getInt(ref r, n)?;
    if len > r.left() { return QpackError.Malformed("a truncated string"); }
    if len > limit { return QpackError.TooLarge; }
    let p = mem.offset(r.p, r.pos);
    r.pos += len;
    if h == 1 { return huffmanDecode(p, len); }
    core.strFromBytes(p, len)
}

// ---------------------------------------------------------------- encoding

// staticIndex finds a static entry: (index of name and value, index of
// the name), -1 for none.
fn staticIndex(view str name, view str value) : (int, int) {
    var nameAt = -1;
    for i in 0..STATIC_COUNT {
        if staticName(i) != name { continue; }
        if nameAt < 0 { nameAt = i; }
        if staticValue(i) == value { return (i, i); }
    }
    (-1, nameAt)
}

// encodeFields writes a field section (lower-case names) with the static
// table only: Required Insert Count 0, Base 0.
fn encodeFields(view List<http.Header> fields, bool huffman = true) : List<u8> unsafe {
    var b = tls.Buf.withCapacity(64 + 32 * fields.len());
    ref b.put8(0);
    ref b.put8(0);
    for f in fields {
        let (full, nameAt) = staticIndex(f.name, f.value);
        if full >= 0 {
            // indexed field line, static: 11xxxxxx
            putInt(ref b, 6, 0xc0, full);
        } else if nameAt >= 0 {
            // literal with a static name reference: 0101xxxx
            putInt(ref b, 4, 0x50, nameAt);
            putString(ref b, 7, 0, f.value, huffman);
        } else {
            // literal with a literal name: 0010Hxxx
            putString(ref b, 3, 0x20, f.name, huffman);
            putString(ref b, 7, 0, f.value, huffman);
        }
    }
    b.toList()
}

// ---------------------------------------------------------------- decoding

struct Entry {
    str name;
    str value;
}

fn entrySize(view Entry e) : int { e.name.len + e.value.len + 32 }

// Decoder decodes field sections and follows the peer's encoder stream.
struct Decoder {
    int maxCapacity = 0;              // what this side advertised (SETTINGS_QPACK_MAX_TABLE_CAPACITY)
    int capacity = 0;
    int size = 0;
    List<Entry> entries = List<Entry>();   // the dynamic table, oldest first
    int dropped = 0;                  // entries evicted: entries[i] has absolute index dropped + i
    int inserts = 0;                  // the Insert Count
    int acked = 0;                    // inserts acknowledged to the peer (Insert Count Increment)
    tls.Buf pending = tls.Buf.new();  // encoder stream bytes of an instruction not yet whole
    int maxFieldSection = 65536;

    fn new(int maxCapacity) : Decoder { Decoder { maxCapacity: maxCapacity } }

    // entry is the dynamic entry with absolute index abs.
    fn entry(view self, int abs) : Entry ! QpackError {
        if abs < self.dropped || abs >= self.inserts { return QpackError.Malformed("dynamic table entry {abs} is not there"); }
        self.entries[abs - self.dropped]
    }

    priv fn evictTo(ref self, int limit) : void ! QpackError {
        while self.size > limit && self.entries.len() > 0 {
            self.size -= entrySize(self.entries[0]);
            ref self.entries.remove(0);
            self.dropped += 1;
        }
        if self.size > limit { return QpackError.Malformed("the dynamic table overflows"); }
    }

    priv fn insert(ref self, Entry e) : void ! QpackError {
        let n = entrySize(e);
        if n > self.capacity { return QpackError.Malformed("an entry larger than the table"); }
        ref self.evictTo(self.capacity - n)?;
        self.size += n;
        ref self.entries.push(e);
        self.inserts += 1;
    }

    // encoderStream takes bytes of the peer's encoder stream and returns
    // what to send on this side's decoder stream (Insert Count Increment).
    fn encoderStream(ref self, view List<u8> data) : List<u8> ! QpackError unsafe {
        ref self.pending.bytes(data);
        var r = tls.Rd.of(self.pending.data(), self.pending.len());
        loop {
            if r.isEmpty() { break; }
            let start = r.pos;
            let ok = ref self.instruction(ref r);
            match ok {
                Ok(done) => {
                    if !done {
                        // an instruction not yet whole: wait for more
                        r.pos = start;
                        break;
                    }
                },
                Err(e) => { return e; },
            }
        }
        ref self.pending.consume(r.pos);
        var out = tls.Buf.new();
        if self.inserts > self.acked {
            putInt(ref out, 6, 0x00, self.inserts - self.acked);
            self.acked = self.inserts;
        }
        out.toList()
    }

    // instruction runs one encoder instruction; false when the bytes end
    // before it does.
    priv fn instruction(ref self, ref tls.Rd r) : bool ! QpackError unsafe {
        let b = int(r.p[r.pos]);
        var probe = r;
        if (b & 0x80) != 0 {
            // Insert With Name Reference: 1Txxxxxx, then the value
            let isStatic = (b & 0x40) != 0;
            let idx = match getInt(ref probe, 6) {
                Ok(v) => v,
                Err(e) => { return probe.bad || isTruncated(e) ? false : e; },
            };
            if probe.bad { return false; }
            let value = match getString(ref probe, 7, self.maxFieldSection) {
                Ok(v) => v,
                Err(e) => { return probe.bad || isTruncated(e) ? false : e; },
            };
            if probe.bad { return false; }
            if isStatic && idx >= STATIC_COUNT { return QpackError.Malformed("static index {idx}"); }
            var name = "";
            if isStatic { name = staticName(idx); } else { name = (self.entry(self.inserts - 1 - idx)?).name; }
            ref self.insert(Entry { name: name, value: value })?;
        } else if (b & 0x40) != 0 {
            // Insert With Literal Name: 01Hxxxxx name, then the value
            let name = match getString(ref probe, 5, self.maxFieldSection) {
                Ok(v) => v,
                Err(e) => { return probe.bad || isTruncated(e) ? false : e; },
            };
            let value = match getString(ref probe, 7, self.maxFieldSection) {
                Ok(v) => v,
                Err(e) => { return probe.bad || isTruncated(e) ? false : e; },
            };
            if probe.bad { return false; }
            ref self.insert(Entry { name: name, value: value })?;
        } else if (b & 0x20) != 0 {
            // Set Dynamic Table Capacity: 001xxxxx
            let cap = match getInt(ref probe, 5) {
                Ok(v) => v,
                Err(e) => { return probe.bad || isTruncated(e) ? false : e; },
            };
            if probe.bad { return false; }
            if cap > self.maxCapacity { return QpackError.Malformed("table capacity {cap} over {self.maxCapacity}"); }
            self.capacity = cap;
            ref self.evictTo(cap)?;
        } else {
            // Duplicate: 000xxxxx
            let idx = match getInt(ref probe, 5) {
                Ok(v) => v,
                Err(e) => { return probe.bad || isTruncated(e) ? false : e; },
            };
            if probe.bad { return false; }
            let e = self.entry(self.inserts - 1 - idx)?;
            ref self.insert(e)?;
        }
        r.pos = probe.pos;
        true
    }

    // decode decodes a field section, and returns its fields and what to
    // send on the decoder stream (a Section Acknowledgment for stream id
    // when it used the dynamic table).
    fn decode(ref self, view List<u8> data, int streamId) : (List<http.Header>, List<u8>) ! QpackError unsafe {
        var r = tls.Rd.over(data);
        let enc = getInt(ref r, 8)?;
        var ric = 0;
        if enc != 0 {
            let maxEntries = self.maxCapacity / 32;
            let full = 2 * maxEntries;
            if full == 0 || enc > full { return QpackError.Malformed("Required Insert Count {enc}"); }
            let maxValue = self.inserts + maxEntries;
            let maxWrapped = (maxValue / full) * full;
            ric = maxWrapped + enc - 1;
            if ric > maxValue {
                if ric <= full { return QpackError.Malformed("Required Insert Count {enc}"); }
                ric -= full;
            }
            if ric == 0 { return QpackError.Malformed("Required Insert Count {enc}"); }
        }
        if r.isEmpty() { return QpackError.Malformed("a truncated field section prefix"); }
        let sign = (int(r.p[r.pos]) & 0x80) != 0;
        let delta = getInt(ref r, 7)?;
        let base = sign ? ric - delta - 1 : ric + delta;
        if base < 0 { return QpackError.Malformed("Base {base}"); }
        // no blocked streams: everything referred to must be here
        if ric > self.inserts { return QpackError.Malformed("a field section waits for dynamic table entries (blocked)"); }
        var out = List<http.Header>();
        var total = 0;
        while !r.isEmpty() {
            let b = int(r.p[r.pos]);
            var name = "";
            var value = "";
            if (b & 0x80) != 0 {
                // indexed field line: 1Txxxxxx
                let idx = getInt(ref r, 6)?;
                if (b & 0x40) != 0 {
                    if idx >= STATIC_COUNT { return QpackError.Malformed("static index {idx}"); }
                    name = staticName(idx);
                    value = staticValue(idx);
                } else {
                    let e = self.dynamic(base - 1 - idx, ric)?;
                    name = e.name;
                    value = e.value;
                }
            } else if (b & 0x40) != 0 {
                // literal with a name reference: 01NTxxxx
                let idx = getInt(ref r, 4)?;
                if (b & 0x10) != 0 {
                    if idx >= STATIC_COUNT { return QpackError.Malformed("static index {idx}"); }
                    name = staticName(idx);
                } else {
                    name = (self.dynamic(base - 1 - idx, ric)?).name;
                }
                value = getString(ref r, 7, self.maxFieldSection)?;
            } else if (b & 0x20) != 0 {
                // literal with a literal name: 001NHxxx
                name = getString(ref r, 3, self.maxFieldSection)?;
                value = getString(ref r, 7, self.maxFieldSection)?;
            } else if (b & 0x10) != 0 {
                // indexed field line with a post-base index: 0001xxxx
                let idx = getInt(ref r, 4)?;
                let e = self.dynamic(base + idx, ric)?;
                name = e.name;
                value = e.value;
            } else {
                // literal with a post-base name reference: 0000Nxxx
                let idx = getInt(ref r, 3)?;
                name = (self.dynamic(base + idx, ric)?).name;
                value = getString(ref r, 7, self.maxFieldSection)?;
            }
            if r.bad { return QpackError.Malformed("a truncated field line"); }
            total += name.len + value.len + 32;
            if total > self.maxFieldSection { return QpackError.TooLarge; }
            ref out.push(http.Header { name: name, value: value });
        }
        var ack = tls.Buf.new();
        if ric > 0 { putInt(ref ack, 7, 0x80, streamId); }
        (out, ack.toList())
    }

    priv fn dynamic(view self, int abs, int ric) : Entry ! QpackError {
        if abs < 0 || abs >= ric { return QpackError.Malformed("dynamic index {abs} outside the Required Insert Count {ric}"); }
        self.entry(abs)
    }
}

fn isTruncated(view QpackError e) : bool {
    match e {
        Malformed(w) => w.startsWith("a truncated") || w.startsWith("a missing"),
        _ => false,
    }
}

// streamCancellation is the decoder stream instruction for a stream
// reset before its field section was read.
fn streamCancellation(int streamId) : List<u8> {
    var b = tls.Buf.new();
    putInt(ref b, 6, 0x40, streamId);
    b.toList()
}

impl QpackError {
    fn message(view self) : str {
        match self {
            Malformed(w) => "qpack: {w}",
            Huffman => "qpack: bad Huffman coding",
            TooLarge => "qpack: field section too large",
        }
    }
}
