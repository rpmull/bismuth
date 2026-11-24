// Ogg Vorbis decoding: Ogg pages and packets (CRC-checked, other logical
// streams and chained streams' later links skipped), then Vorbis I:
// codebooks, floor 1, residues 0, 1 and 2, channel coupling, the inverse
// MDCT and overlap-add, with the first frame and the last page's granule
// position trimming the output as libvorbis does. It is a port of
// stb_vorbis (Sean Barrett, public domain), whose samples it gives;
// floor 0, used by no encoder since 2001, is refused, as stb_vorbis
// refuses it.

const VORBIS_FAST = 10;            // the fast Huffman table's bits
const VORBIS_NO_CODE = 255;

// ---------------------------------------------------------------- Ogg

// OggReader gives the packets of an Ogg file's first logical stream.
struct OggReader {
    *u8 p;              // the file
    int len;
    int pos;            // the next page
    int serial = -1;    // the stream followed, once its first page is read
    List<u8> segs = List<u8>();
    int seg = 0;        // the next segment of the page
    int lastDone = -1;  // the page's last segment that ends a packet
    int granule = -1;   // the page's granule position (-1: none)
    bool lastPage = false;
    bool pageOpen = false;
    int data = 0;       // where the page's next segment's bytes start
    bool drop = false;  // a page was lost: drop the packet continued from it
    List<u32> crc = List<u32>();
}

fn oggCrcTable() : List<u32> {
    var t = List<u32>.withCapacity(256);
    for i in 0..256 {
        var u32 s = u32(i) << 24;
        for j in 0..8 { s = (s << 1) ^ ((s & 2147483648) != 0 ? 79764919u32 : 0u32); }
        ref t.push(s);
    }
    t
}

impl OggReader {
    // page opens the next page of the stream, skipping damaged pages and
    // pages of other streams; false at the end of the file.
    fn page(ref self) : bool unsafe {
        let tp = mem.cast<u32>(self.crc.asSlice().data());
        while self.pos + 27 <= self.len {
            let h = mem.offset(self.p, self.pos);
            if !(h[0] == 79 && h[1] == 103 && h[2] == 103 && h[3] == 83) || h[4] != 0 {
                self.pos += 1;
                continue;
            }
            let nseg = int(h[26]);
            if self.pos + 27 + nseg > self.len { return false; }
            var size = 27 + nseg;
            for i in 0..nseg { size += int(h[27 + i]); }
            if self.pos + size > self.len { return false; }
            // the CRC, computed with its own field as zeros
            var u32 c = 0;
            for i in 0..size {
                let b = (i >= 22 && i < 26) ? 0u32 : u32(h[i]);
                c = (c << 8) ^ tp[int(((c >> 24) ^ b) & 255)];
            }
            let want = u32(h[22]) | (u32(h[23]) << 8) | (u32(h[24]) << 16) | (u32(h[25]) << 24);
            if c != want {
                self.pos += 1;
                self.drop = true;
                continue;
            }
            let serial = int(h[14]) | (int(h[15]) << 8) | (int(h[16]) << 16) | (int(h[17]) << 24);
            if self.serial < 0 { self.serial = serial; }
            if serial != self.serial || ((h[5] & 2) != 0 && self.pageOpen) {
                // another stream, or a chained stream's next link
                self.pos += size;
                if serial == self.serial { return false; }
                continue;
            }
            self.pageOpen = true;
            ref self.segs.clear();
            for i in 0..nseg { ref self.segs.push(h[27 + i]); }
            self.seg = 0;
            self.data = self.pos + 27 + nseg;
            self.lastPage = (h[5] & 4) != 0;
            var g = 0;
            for i in 0..8 { g = g | (int(h[6 + i]) << (8 * i)); }
            self.granule = g;
            self.lastDone = -1;
            if g != -1 {
                var i = nseg - 1;
                while i >= 0 && self.segs[i] == 255 { i -= 1; }
                self.lastDone = i;
            }
            if (h[5] & 1) != 0 && self.drop {
                // the start of this packet was on a lost page
                while self.seg < nseg && self.segs[self.seg] == 255 {
                    self.data += 255;
                    self.seg += 1;
                }
                if self.seg < nseg {
                    self.data += int(self.segs[self.seg]);
                    self.seg += 1;
                }
            }
            self.drop = false;
            self.pos += size;
            return true;
        }
        false
    }

    // packet reads the next packet into out (with 8 zero bytes after it)
    // and returns its length, or -1 at the end; known is the page's
    // granule position when the packet is the last that ends on its page,
    // else -1.
    fn packet(ref self, ref List<u8> out, ref int known, ref bool last) : int unsafe {
        ref out.clear();
        known = -1;
        last = false;
        var started = false;
        loop {
            if !self.pageOpen || self.seg >= self.segs.len() {
                if !ref self.page() { return -1; }
                if started && self.drop { ref out.clear(); }
            }
            if self.seg >= self.segs.len() { continue; }
            let n = int(self.segs[self.seg]);
            let src = mem.offset(self.p, self.data);
            for i in 0..n { ref out.push(src[i]); }
            self.data += n;
            started = true;
            let which = self.seg;
            self.seg += 1;
            if n < 255 {
                if which == self.lastDone {
                    known = self.granule;
                    last = self.lastPage;
                }
                let len = out.len();
                for i in 0..8 { ref out.push(0); }
                return len;
            }
        }
    }
}

// ---------------------------------------------------------------- bits

// VBits reads a packet's bits, least significant first. Reading past the
// end gives zeros and marks the packet as ended, as stb_vorbis does.
struct VBits {
    *u8 p;          // the packet, with 8 zero bytes after it
    int pos;        // in bits
    int bits;
}

impl VBits {
    fn get(ref self, int n) : int unsafe {
        if n == 0 { return 0; }
        if self.pos + n > self.bits {
            self.pos = self.bits + 1;
            return 0;
        }
        let w = mem.cast<u64>(mem.offset(self.p, self.pos >> 3))[0] >> u64(self.pos & 7);
        self.pos += n;
        if n >= 57 { return int(w); }
        int(w & ((1u64 << u64(n)) - 1))
    }

    fn get32(ref self) : int unsafe {
        let lo = ref self.get(16);
        let hi = ref self.get(16);
        lo | (hi << 16)
    }

    // ended reports whether a read went past the end.
    fn ended(view self) : bool { self.pos > self.bits }
}

fn bitReverse(u32 n0) : u32 {
    var n = n0;
    n = ((n & 2863311530) >> 1) | ((n & 1431655765) << 1);
    n = ((n & 3435973836) >> 2) | ((n & 858993459) << 2);
    n = ((n & 4042322160) >> 4) | ((n & 252645135) << 4);
    n = ((n & 4278255360) >> 8) | ((n & 16711935) << 8);
    (n >> 16) | (n << 16)
}

// ilog is the spec's: ilog(1) = 1, ilog(2) = 2, ilog(4) = 3, ilog(0) = 0.
fn ilog(int n) : int {
    if n <= 0 { return 0; }
    64 - core.clz(n)
}

// ---------------------------------------------------------------- codebooks

struct VBook {
    int dim;
    int entries;
    List<u8> lengths;       // per symbol; VORBIS_NO_CODE when unused
    List<i32> fast;         // 2^VORBIS_FAST: the symbol a code starts, or -1
    List<u32> sorted;       // the longer codes, most significant bit first, sorted
    List<i32> sortedSym;
    int lookup;             // 0: scalar only
    List<f32> vq;           // dim values per symbol
}

impl VBook {
    // decode reads a symbol, or -1 at the end of the packet.
    fn decode(view self, ref VBits b) : int unsafe {
        if b.pos >= b.bits { return -1; }
        let w = mem.cast<u64>(mem.offset(b.p, b.pos >> 3))[0] >> u64(b.pos & 7);
        let acc = u32(w & 4294967295);
        let fp = mem.cast<i32>(self.fast.asSlice().data());
        var s = int(fp[int(acc & 1023)]);
        if s < 0 {
            // a code longer than the fast table: binary search
            let n0 = self.sortedSym.len();
            if n0 == 0 { return -1; }
            let code = bitReverse(acc);
            let sp = mem.cast<u32>(self.sorted.asSlice().data());
            var x = 0;
            var n = n0;
            while n > 1 {
                let m = x + (n >> 1);
                if sp[m] <= code {
                    x = m;
                    n -= n >> 1;
                } else {
                    n = n >> 1;
                }
            }
            s = int(self.sortedSym[x]);
        }
        let l = int(self.lengths[s]);
        if b.pos + l > b.bits {
            b.pos = b.bits;
            return -1;
        }
        b.pos += l;
        s
    }
}

// vbookCodes assigns the codewords of lengths, as the spec does; false
// for an over-full code. Codes are returned bit-reversed (as read).
fn vbookCodes(view List<u8> lengths, ref List<u32> codes) : bool {
    var [32]u32 avail;
    for i in 0..32 { avail[i] = 0; }
    let n = lengths.len();
    var k = 0;
    while k < n && lengths[k] == VORBIS_NO_CODE { k += 1; }
    for i in 0..n { ref codes.push(0); }
    if k == n { return true; }
    let lk = int(lengths[k]);
    for i in 1..=lk { avail[i] = 1u32 << u32(32 - i); }
    for i in (k + 1)..n {
        let len = int(lengths[i]);
        if len == VORBIS_NO_CODE { continue; }
        var z = len;
        while z > 0 && avail[z] == 0 { z -= 1; }
        if z == 0 { return false; }
        let res = avail[z];
        avail[z] = 0;
        codes[i] = bitReverse(res);
        if z != len {
            var y = len;
            while y > z {
                avail[y] = res + (1u32 << u32(32 - y));
                y -= 1;
            }
        }
    }
    true
}

fn vbookRead(ref VBits b) : VBook ! AudioError {
    if ref b.get(24) != 5653314 { return AudioError.BadData("Vorbis: bad codebook"); }
    let dim = ref b.get(16);
    let entries = ref b.get(24);
    if dim == 0 && entries != 0 { return AudioError.BadData("Vorbis: bad codebook"); }
    var lengths = List<u8>.withCapacity(entries);
    let ordered = ref b.get(1);
    if ordered != 0 {
        var cur = 0;
        var len = ref b.get(5) + 1;
        while cur < entries {
            let n = ref b.get(ilog(entries - cur));
            if len >= 32 || cur + n > entries { return AudioError.BadData("Vorbis: bad codebook lengths"); }
            for i in 0..n { ref lengths.push(u8(len)); }
            cur += n;
            len += 1;
        }
    } else {
        let sparse = ref b.get(1);
        for j in 0..entries {
            let present = sparse != 0 ? ref b.get(1) : 1;
            if present != 0 {
                let l = ref b.get(5) + 1;
                if l == 32 { return AudioError.BadData("Vorbis: bad codebook lengths"); }
                ref lengths.push(u8(l));
            } else {
                ref lengths.push(VORBIS_NO_CODE);
            }
        }
    }
    var codes = List<u32>();
    if !vbookCodes(lengths, ref codes) { return AudioError.BadData("Vorbis: an over-full codebook"); }
    var fast = List<i32>.withCapacity(1 << VORBIS_FAST);
    for i in 0..(1 << VORBIS_FAST) { ref fast.push(-1); }
    var pairs = List<(u32, int)>();
    for i in 0..entries {
        let l = int(lengths[i]);
        if l == VORBIS_NO_CODE { continue; }
        if l <= VORBIS_FAST {
            var z = int(codes[i]);
            while z < (1 << VORBIS_FAST) {
                fast[z] = i32(i);
                z += 1 << l;
            }
        } else {
            ref pairs.push((bitReverse(codes[i]), i));
        }
    }
    ref pairs.sortByInPlace((x, y) => x.0 < y.0);
    var sorted = List<u32>.withCapacity(pairs.len() + 1);
    var sortedSym = List<i32>.withCapacity(pairs.len());
    for pr in pairs {
        ref sorted.push(pr.0);
        ref sortedSym.push(i32(pr.1));
    }
    ref sorted.push(4294967295);
    let lookup = ref b.get(4);
    if lookup > 2 { return AudioError.BadData("Vorbis: bad codebook lookup type"); }
    var vq = List<f32>();
    if lookup > 0 {
        let minimum = float32Unpack(ref b.get(32));
        let delta = float32Unpack(ref b.get(32));
        let valueBits = ref b.get(4) + 1;
        let seqP = ref b.get(1) != 0;
        var lookupValues = entries * dim;
        if lookup == 1 { lookupValues = lookup1Values(entries, dim); }
        if lookupValues <= 0 { return AudioError.BadData("Vorbis: bad codebook lookup values"); }
        var mults = List<int>.withCapacity(lookupValues);
        for j in 0..lookupValues { ref mults.push(ref b.get(valueBits)); }
        if b.ended() { return AudioError.BadData("Vorbis: the setup header ends early"); }
        ref vq.reserve(entries * dim);
        for j in 0..entries {
            var last = 0.0f32;
            var div = 1;
            for k in 0..dim {
                let off = lookup == 1 ? (j / div) % lookupValues : j * dim + k;
                let v = f32(mults[off]) * delta + minimum + last;
                ref vq.push(v);
                if seqP { last = v; }
                if lookup == 1 { div *= lookupValues; }
            }
        }
    }
    VBook { dim: dim, entries: entries, lengths: lengths, fast: fast, sorted: sorted, sortedSym: sortedSym, lookup: lookup, vq: vq }
}

fn float32Unpack(int x) : f32 {
    let mantissa = x & 2097151;
    let e = (x >> 21) & 1023;
    let m = (x & 2147483648) != 0 ? -f64(mantissa) : f64(mantissa);
    f32(m * cpow(2.0, f64(e - 788)))
}

// lookup1Values is the largest r with r^dim <= entries.
fn lookup1Values(int entries, int dim) : int {
    if dim <= 0 || entries <= 0 { return -1; }
    var r = int((f64(entries).ln() / f64(dim)).exp().floor());
    if r < 0 { r = 0; }
    while powAtMost(r + 1, dim, entries) { r += 1; }
    while r > 0 && !powAtMost(r, dim, entries) { r -= 1; }
    r
}

fn powAtMost(int b, int e, int limit) : bool {
    var p = 1;
    for i in 0..e {
        p *= b;
        if p > limit { return false; }
    }
    true
}

// ---------------------------------------------------------------- setup

struct VFloor {
    int partitions;
    List<int> partClass;
    List<int> classDim;      // 16
    List<int> classSub;
    List<int> classMaster;
    List<int> subBooks;      // 16 x 8
    int mult;
    int values;
    List<int> xlist;
    List<int> order;         // xlist's indices by x
    List<int> low;
    List<int> high;
}

struct VResidue {
    int kind;
    int begin;
    int end;
    int partSize;
    int classes;
    int classbook;
    List<int> books;         // classes x 8, -1: none
    List<int> classdata;     // the class book's entries x its dimensions
}

struct VMapping {
    int coupling;
    List<int> magnitude;
    List<int> angle;
    List<int> mux;           // per channel
    int submaps;
    List<int> submapFloor;
    List<int> submapResidue;
}

struct VorbisDecoder : Decoder {
    List<u8> file;           // the file, then 8 zero bytes
    OggReader ogg;
    int srcCh;
    int bs0;
    int bs1;
    List<Shared<VBook>> books;
    List<VFloor> floors;
    List<VResidue> residues;
    List<VMapping> mappings;
    List<int> modeBlock;
    List<int> modeMapping;
    // per block size: twiddles, window, bit reversal
    List<f32> a0;
    List<f32> b0;
    List<f32> c0;
    List<f32> a1;
    List<f32> b1;
    List<f32> c1;
    List<f32> win0;
    List<f32> win1;
    List<int> rev0;
    List<int> rev1;
    // decoding
    List<f32> chan;          // srcCh x bs1
    List<f32> prev;          // srcCh x bs1 / 2
    List<int> finalY;        // srcCh x the longest floor
    int maxValues;
    List<f32> tmp;           // the IMDCT's scratch
    List<u8> pkt;
    List<int> classScratch;
    int prevLen = 0;
    bool firstDecode = true;
    int loc = 0;
    bool locValid = false;
    int discard = 0;
    OggReader start;         // the reader where the audio starts
    int rightCh;             // the channel played on the right
}

// vorbisOpen reads an Ogg Vorbis file's three headers.
fn vorbisOpen(view List<u8> bytes) : Shared<VorbisDecoder> ! AudioError unsafe {
    var file = List<u8>.withCapacity(bytes.len() + 8);
    for x in bytes { ref file.push(x); }
    for i in 0..8 { ref file.push(0); }
    var ogg = OggReader { p: mem.cast<u8>(file.asSlice().data()), len: bytes.len(), pos: 0, crc: oggCrcTable() };
    var pkt = List<u8>();
    var known = -1;
    var last = false;
    // identification
    var n = ref ogg.packet(ref pkt, ref known, ref last);
    if n < 30 || pkt[0] != 1 || !vorbisMagic(pkt) { return AudioError.BadData("Vorbis: no identification header"); }
    var b = VBits { p: mem.cast<u8>(pkt.asSlice().data()), pos: 56, bits: n * 8 };
    if ref b.get32() != 0 { return AudioError.Unsupported("Vorbis: a version other than 1"); }
    let ch = ref b.get(8);
    let rate = ref b.get32();
    if ch == 0 || rate <= 0 { return AudioError.BadData("Vorbis: no channels or sample rate"); }
    ref b.get32();
    ref b.get32();
    ref b.get32();
    let log0 = ref b.get(4);
    let log1 = ref b.get(4);
    if log0 < 6 || log0 > 13 || log1 < 6 || log1 > 13 || log0 > log1 { return AudioError.BadData("Vorbis: bad block sizes"); }
    if ref b.get(1) == 0 { return AudioError.BadData("Vorbis: bad identification header"); }
    // comments
    n = ref ogg.packet(ref pkt, ref known, ref last);
    if n < 7 || pkt[0] != 3 || !vorbisMagic(pkt) { return AudioError.BadData("Vorbis: no comment header"); }
    // setup
    n = ref ogg.packet(ref pkt, ref known, ref last);
    if n < 7 || pkt[0] != 5 || !vorbisMagic(pkt) { return AudioError.BadData("Vorbis: no setup header"); }
    let audioPos = ogg.pos;
    let start = ogg;
    b = VBits { p: mem.cast<u8>(pkt.asSlice().data()), pos: 56, bits: n * 8 };
    var books = List<Shared<VBook>>();
    let nbooks = ref b.get(8) + 1;
    for i in 0..nbooks {
        let bk = vbookRead(ref b)?;
        ref books.push(new VBook { dim: bk.dim, entries: bk.entries, lengths: bk.lengths, fast: bk.fast, sorted: bk.sorted, sortedSym: bk.sortedSym, lookup: bk.lookup, vq: bk.vq });
    }
    let ntime = ref b.get(6) + 1;
    for i in 0..ntime {
        if ref b.get(16) != 0 { return AudioError.BadData("Vorbis: bad time domain transform"); }
    }
    var floors = List<VFloor>();
    var maxValues = 2;
    let nfloors = ref b.get(6) + 1;
    for i in 0..nfloors {
        let kind = ref b.get(16);
        if kind == 0 { return AudioError.Unsupported("Vorbis: floor 0"); }
        if kind != 1 { return AudioError.BadData("Vorbis: floor type {kind}"); }
        let fl = vfloorRead(ref b, nbooks)?;
        if fl.values > maxValues { maxValues = fl.values; }
        ref floors.push(fl);
    }
    var residues = List<VResidue>();
    let nres = ref b.get(6) + 1;
    for i in 0..nres { ref residues.push(vresidueRead(ref b, books)?); }
    var mappings = List<VMapping>();
    let nmap = ref b.get(6) + 1;
    for i in 0..nmap {
        if ref b.get(16) != 0 { return AudioError.BadData("Vorbis: mapping type"); }
        var m = VMapping { coupling: 0, magnitude: List<int>(), angle: List<int>(), mux: List<int>(), submaps: 1, submapFloor: List<int>(), submapResidue: List<int>() };
        if ref b.get(1) != 0 { m.submaps = ref b.get(4) + 1; }
        if ref b.get(1) != 0 {
            m.coupling = ref b.get(8) + 1;
            if m.coupling > ch { return AudioError.BadData("Vorbis: bad coupling"); }
            for k in 0..m.coupling {
                let mg = ref b.get(ilog(ch - 1));
                let an = ref b.get(ilog(ch - 1));
                if mg >= ch || an >= ch || mg == an { return AudioError.BadData("Vorbis: bad coupling"); }
                ref m.magnitude.push(mg);
                ref m.angle.push(an);
            }
        }
        if ref b.get(2) != 0 { return AudioError.BadData("Vorbis: bad mapping"); }
        for j in 0..ch {
            let mx = m.submaps > 1 ? ref b.get(4) : 0;
            if mx >= m.submaps { return AudioError.BadData("Vorbis: bad mapping"); }
            ref m.mux.push(mx);
        }
        for j in 0..m.submaps {
            ref b.get(8);
            let fl = ref b.get(8);
            let rs = ref b.get(8);
            if fl >= nfloors || rs >= nres { return AudioError.BadData("Vorbis: bad mapping"); }
            ref m.submapFloor.push(fl);
            ref m.submapResidue.push(rs);
        }
        ref mappings.push(m);
    }
    var modeBlock = List<int>();
    var modeMapping = List<int>();
    let nmodes = ref b.get(6) + 1;
    for i in 0..nmodes {
        ref modeBlock.push(ref b.get(1));
        let wt = ref b.get(16);
        let tt = ref b.get(16);
        let mp = ref b.get(8);
        if wt != 0 || tt != 0 || mp >= nmap { return AudioError.BadData("Vorbis: bad mode"); }
        ref modeMapping.push(mp);
    }
    if b.ended() { return AudioError.BadData("Vorbis: the setup header ends early"); }
    let bs0 = 1 << log0;
    let bs1 = 1 << log1;
    // the last page's granule position: the stream's length
    var total = -1;
    var at = bytes.len() - 14;
    while at >= audioPos {
        if bytes[at] == 79 && bytes[at + 1] == 103 && bytes[at + 2] == 103 && bytes[at + 3] == 83 && bytes[at + 4] == 0 {
            var g = 0;
            for i in 0..8 { g = g | (int(bytes[at + 6 + i]) << (8 * i)); }
            if g >= 0 { total = g; }
            break;
        }
        at -= 1;
    }
    var d = new VorbisDecoder {
        ch: ch > 2 ? 2 : ch,
        hz: rate,
        total: total,
        file: file,
        ogg: ogg,
        srcCh: ch,
        bs0: bs0,
        bs1: bs1,
        books: books,
        floors: floors,
        residues: residues,
        mappings: mappings,
        modeBlock: modeBlock,
        modeMapping: modeMapping,
        a0: List<f32>(), b0: List<f32>(), c0: List<f32>(),
        a1: List<f32>(), b1: List<f32>(), c1: List<f32>(),
        win0: vorbisWindow(bs0), win1: vorbisWindow(bs1),
        rev0: vorbisBitrev(bs0), rev1: vorbisBitrev(bs1),
        chan: zerosF32(ch * bs1, 0.0),
        prev: zerosF32(ch * bs1 / 2, 0.0),
        finalY: zerosInt(ch * maxValues, 0),
        maxValues: maxValues,
        tmp: zerosF32(bs1 / 2, 0.0),
        pkt: List<u8>(),
        classScratch: List<int>(),
        start: start,
        // Vorbis orders 3 or more channels front left, centre, front right
        // (but four as front left, front right, rear left, rear right)
        rightCh: ch == 2 || ch == 4 ? 1 : (ch > 2 ? 2 : 0),
    };
    vorbisTwiddles(bs0, ref d.a0, ref d.b0, ref d.c0);
    vorbisTwiddles(bs1, ref d.a1, ref d.b1, ref d.c1);
    // the ogg reader points into the decoder's own copy of the file
    d.ogg.p = mem.cast<u8>(d.file.asSlice().data());
    d.start.p = d.ogg.p;
    ref d.pumpFirst();
    d
}

fn vorbisMagic(view List<u8> p) : bool {
    p[1] == 118 && p[2] == 111 && p[3] == 114 && p[4] == 98 && p[5] == 105 && p[6] == 115
}

fn vfloorRead(ref VBits b, int nbooks) : VFloor ! AudioError {
    var g = VFloor {
        partitions: ref b.get(5), partClass: List<int>(), classDim: List<int>(), classSub: List<int>(),
        classMaster: List<int>(), subBooks: List<int>(), mult: 0, values: 2, xlist: List<int>(),
        order: List<int>(), low: List<int>(), high: List<int>(),
    };
    var maxClass = -1;
    for j in 0..g.partitions {
        let c = ref b.get(4);
        ref g.partClass.push(c);
        if c > maxClass { maxClass = c; }
    }
    for j in 0..16 {
        ref g.classDim.push(0);
        ref g.classSub.push(0);
        ref g.classMaster.push(0);
        for k in 0..8 { ref g.subBooks.push(-1); }
    }
    for j in 0..=maxClass {
        g.classDim[j] = ref b.get(3) + 1;
        g.classSub[j] = ref b.get(2);
        if g.classSub[j] != 0 {
            g.classMaster[j] = ref b.get(8);
            if g.classMaster[j] >= nbooks { return AudioError.BadData("Vorbis: bad floor"); }
        }
        for k in 0..(1 << g.classSub[j]) {
            let bk = ref b.get(8) - 1;
            if bk >= nbooks { return AudioError.BadData("Vorbis: bad floor"); }
            g.subBooks[j * 8 + k] = bk;
        }
    }
    g.mult = ref b.get(2) + 1;
    let rangebits = ref b.get(4);
    ref g.xlist.push(0);
    ref g.xlist.push(1 << rangebits);
    for j in 0..g.partitions {
        let c = g.partClass[j];
        for k in 0..g.classDim[c] { ref g.xlist.push(ref b.get(rangebits)); }
    }
    g.values = g.xlist.len();
    if g.values > 65 * 4 { return AudioError.BadData("Vorbis: bad floor"); }
    // sorted by x (no two equal), and each point's neighbours
    var idx = List<int>();
    for j in 0..g.values { ref idx.push(j); }
    let xs = g.xlist.clone();
    ref idx.sortByInPlace((p, q) => xs[p] < xs[q]);
    for j in 0..(g.values - 1) {
        if xs[idx[j]] == xs[idx[j + 1]] { return AudioError.BadData("Vorbis: bad floor"); }
    }
    g.order = idx;
    ref g.low.push(0);
    ref g.low.push(0);
    ref g.high.push(0);
    ref g.high.push(0);
    for j in 2..g.values {
        var lo = 0;
        var hi = 0;
        var lx = -1;
        var hx = 65536;
        for i in 0..j {
            if xs[i] > lx && xs[i] < xs[j] {
                lo = i;
                lx = xs[i];
            }
            if xs[i] < hx && xs[i] > xs[j] {
                hi = i;
                hx = xs[i];
            }
        }
        ref g.low.push(lo);
        ref g.high.push(hi);
    }
    g
}

fn vresidueRead(ref VBits b, view List<Shared<VBook>> books) : VResidue ! AudioError {
    let kind = ref b.get(16);
    if kind > 2 { return AudioError.BadData("Vorbis: residue type {kind}"); }
    var r = VResidue {
        kind: kind, begin: ref b.get(24), end: ref b.get(24), partSize: ref b.get(24) + 1,
        classes: ref b.get(6) + 1, classbook: ref b.get(8), books: List<int>(), classdata: List<int>(),
    };
    if r.end < r.begin || r.classbook >= books.len() { return AudioError.BadData("Vorbis: bad residue"); }
    var cascade = List<int>();
    for j in 0..r.classes {
        let lo = ref b.get(3);
        let hi = ref b.get(1) != 0 ? ref b.get(5) : 0;
        ref cascade.push(hi * 8 + lo);
    }
    for j in 0..r.classes {
        for k in 0..8 {
            if (cascade[j] & (1 << k)) != 0 {
                let bk = ref b.get(8);
                if bk >= books.len() { return AudioError.BadData("Vorbis: bad residue"); }
                ref r.books.push(bk);
            } else {
                ref r.books.push(-1);
            }
        }
    }
    let cb = books[r.classbook];
    for j in 0..cb.entries {
        var temp = j;
        let first = r.classdata.len();
        for k in 0..cb.dim { ref r.classdata.push(0); }
        var k = cb.dim - 1;
        while k >= 0 {
            r.classdata[first + k] = temp % r.classes;
            temp = temp / r.classes;
            k -= 1;
        }
    }
    r
}

fn vorbisWindow(int n) : List<f32> {
    let n2 = n >> 1;
    var w = List<f32>.withCapacity(n2);
    for i in 0..n2 {
        let s = f32(csin((f64(i) + 0.5) / f64(n2) * 0.5 * PI));
        ref w.push(f32(csin(0.5 * PI * f64(s * s))));
    }
    w
}

fn vorbisTwiddles(int n, ref List<f32> a, ref List<f32> b, ref List<f32> c) {
    let n4 = n >> 2;
    let n8 = n >> 3;
    let f64 pi = PI;
    for k in 0..n4 {
        let k2 = 2 * k;
        ref a.push(f32(ccos(f64(4 * k) * pi / f64(n))));
        ref a.push(f32(-csin(f64(4 * k) * pi / f64(n))));
        ref b.push(f32(ccos(f64(k2 + 1) * pi / f64(n) / 2.0)) * 0.5);
        ref b.push(f32(csin(f64(k2 + 1) * pi / f64(n) / 2.0)) * 0.5);
    }
    for k in 0..n8 {
        let k2 = 2 * k;
        ref c.push(f32(ccos(f64(2 * (k2 + 1)) * pi / f64(n))));
        ref c.push(f32(-csin(f64(2 * (k2 + 1)) * pi / f64(n))));
    }
}

fn vorbisBitrev(int n) : List<int> {
    let ld = ilog(n) - 1;
    let n8 = n >> 3;
    var r = List<int>.withCapacity(n8);
    for i in 0..n8 { ref r.push(int(bitReverse(u32(i)) >> u32(32 - ld + 3)) << 2); }
    r
}

// ---------------------------------------------------------------- decoding

impl VorbisDecoder {
    fn next(ref self, ref List<f32> out) : bool ! AudioError unsafe {
        loop {
            var len = 0;
            var left = 0;
            var right = 0;
            if !ref self.packet(ref len, ref left, ref right) { return false; }
            let n = ref self.finish(len, left, right);
            if n <= 0 { continue; }
            let count = n;
            let c = mem.cast<f32>(self.chan.asSlice().data());
            let l = mem.offset(c, left);
            let r = self.srcCh > 1 ? mem.offset(c, self.rightCh * self.bs1 + left) : l;
            ref out.reserve(count * self.ch);
            if self.ch == 2 {
                for i in 0..count {
                    ref out.push(l[i]);
                    ref out.push(r[i]);
                }
            } else {
                for i in 0..count { ref out.push(l[i]); }
            }
            return true;
        }
    }

    fn restart(ref self) : void ! AudioError unsafe {
        self.ogg = self.start;
        self.prevLen = 0;
        self.firstDecode = true;
        self.loc = 0;
        self.locValid = false;
        self.discard = 0;
        ref self.pumpFirst();
    }

    fn kind(view self) : str { "vorbis" }

    priv fn pumpFirst(ref self) unsafe {
        var len = 0;
        var left = 0;
        var right = 0;
        if ref self.packet(ref len, ref left, ref right) { ref self.finish(len, left, right); }
    }

    // finish overlaps the decoded block with the last one's tail and keeps
    // its own tail; it returns how many frames from left are ready.
    priv fn finish(ref self, int len, int left, int right0) : int unsafe {
        var right = right0;
        let c = mem.cast<f32>(self.chan.asSlice().data());
        let pv = mem.cast<f32>(self.prev.asSlice().data());
        let half = self.bs1 / 2;
        if self.prevLen > 0 {
            let n = self.prevLen;
            let w = n * 2 == self.bs0 ? mem.cast<f32>(self.win0.asSlice().data()) : mem.cast<f32>(self.win1.asSlice().data());
            for i in 0..self.srcCh {
                let cb = mem.offset(c, i * self.bs1 + left);
                let pb = mem.offset(pv, i * half);
                for j in 0..n { cb[j] = cb[j] * w[j] + pb[j] * w[n - 1 - j]; }
            }
        }
        let had = self.prevLen;
        self.prevLen = len - right;
        for i in 0..self.srcCh {
            var j = 0;
            while right + j < len {
                pv[i * half + j] = c[i * self.bs1 + right + j];
                j += 1;
            }
        }
        if had == 0 { return 0; }
        if len < right { right = len; }
        right - left
    }

    // packet decodes the next audio packet into chan; false at the end.
    priv fn packet(ref self, ref int outLen, ref int outLeft, ref int outRight) : bool unsafe {
        var known = -1;
        var lastPage = false;
        loop {
            let n = ref self.ogg.packet(ref self.pkt, ref known, ref lastPage);
            if n < 0 { return false; }
            var b = VBits { p: mem.cast<u8>(self.pkt.asSlice().data()), pos: 0, bits: n * 8 };
            if n == 0 || ref b.get(1) != 0 { continue; }
            let mode = ref b.get(ilog(self.modeBlock.len() - 1));
            if b.ended() || mode >= self.modeBlock.len() { continue; }
            let long = self.modeBlock[mode] == 1;
            let n0 = long ? self.bs1 : self.bs0;
            var prevW = 0;
            var nextW = 0;
            if long {
                prevW = ref b.get(1);
                nextW = ref b.get(1);
            }
            let center = n0 >> 1;
            var leftStart = 0;
            var leftEnd = center;
            var rightStart = center;
            var rightEnd = n0;
            if long && prevW == 0 {
                leftStart = (n0 - self.bs0) >> 2;
                leftEnd = (n0 + self.bs0) >> 2;
            }
            if long && nextW == 0 {
                rightStart = (n0 * 3 - self.bs0) >> 2;
                rightEnd = (n0 * 3 + self.bs0) >> 2;
            }
            ref self.decodeAudio(ref b, n0, self.modeMapping[mode], long);
            // where these samples are in the stream
            let n2 = n0 >> 1;
            if self.firstDecode {
                self.loc = -n2;
                self.discard = n0 - rightEnd;
                self.locValid = true;
                self.firstDecode = false;
            } else if self.discard > 0 {
                if self.discard >= rightStart - leftStart {
                    self.discard -= rightStart - leftStart;
                    leftStart = rightStart;
                } else {
                    leftStart += self.discard;
                    self.discard = 0;
                }
            }
            outLeft = leftStart;
            outRight = rightStart;
            if known != -1 {
                if self.locValid && lastPage {
                    let end = known;
                    if end < self.loc + (rightEnd - leftStart) {
                        var len = end < self.loc ? 0 : end - self.loc;
                        len += leftStart;
                        if len > rightEnd { len = rightEnd; }
                        self.loc += len;
                        outLen = len;
                        return true;
                    }
                }
                self.loc = known - (n2 - leftStart);
                self.locValid = true;
            }
            if self.locValid { self.loc += rightStart - leftStart; }
            outLen = rightEnd;
            return true;
        }
    }

    // decodeAudio decodes an audio packet's floors and residues into chan
    // and turns them into time samples, n of them per channel.
    priv fn decodeAudio(ref self, ref VBits b, int n, int mapIdx, bool long) unsafe {
        let n2 = n >> 1;
        let ch = self.srcCh;
        let mp = self.mappings.slot(mapIdx);
        let c = mem.cast<f32>(self.chan.asSlice().data());
        let fy = mem.cast<int>(self.finalY.asSlice().data());
        var List<bool> zero = List<bool>();
        for i in 0..ch {
            let fl = self.floors.slot(mp[0].submapFloor[mp[0].mux[i]]);
            let y = mem.offset(fy, i * self.maxValues);
            ref zero.push(!ref self.decodeFloor(ref b, fl, y));
        }
        var really = zero.clone();
        for i in 0..mp[0].coupling {
            if !zero[mp[0].magnitude[i]] || !zero[mp[0].angle[i]] {
                zero[mp[0].magnitude[i]] = false;
                zero[mp[0].angle[i]] = false;
            }
        }
        // residues, a submap at a time
        for s in 0..mp[0].submaps {
            var List<int> chans = List<int>();
            var List<bool> skip = List<bool>();
            for j in 0..ch {
                if mp[0].mux[j] == s {
                    ref chans.push(j);
                    ref skip.push(zero[j]);
                }
            }
            ref self.decodeResidue(ref b, mp[0].submapResidue[s], chans, skip, n2);
        }
        // inverse coupling
        var i = mp[0].coupling - 1;
        while i >= 0 {
            let m = mem.offset(c, mp[0].magnitude[i] * self.bs1);
            let a = mem.offset(c, mp[0].angle[i] * self.bs1);
            for j in 0..n2 {
                var m2 = 0.0f32;
                var a2 = 0.0f32;
                if m[j] > 0.0 {
                    if a[j] > 0.0 {
                        m2 = m[j];
                        a2 = m[j] - a[j];
                    } else {
                        a2 = m[j];
                        m2 = m[j] + a[j];
                    }
                } else {
                    if a[j] > 0.0 {
                        m2 = m[j];
                        a2 = m[j] + a[j];
                    } else {
                        a2 = m[j];
                        m2 = m[j] - a[j];
                    }
                }
                m[j] = m2;
                a[j] = a2;
            }
            i -= 1;
        }
        // the floors, then the IMDCT
        for k in 0..ch {
            let t = mem.offset(c, k * self.bs1);
            if really[k] {
                for j in 0..n2 { t[j] = 0.0; }
            } else {
                let fl = self.floors.slot(mp[0].submapFloor[mp[0].mux[k]]);
                drawFloor(fl, mem.offset(fy, k * self.maxValues), t, n2);
            }
        }
        for k in 0..ch { ref self.imdct(mem.offset(c, k * self.bs1), n, long); }
    }

    // decodeFloor reads a channel's floor 1 into y (unused points -1);
    // false when the channel is silent in this packet.
    priv fn decodeFloor(ref self, ref VBits b, *VFloor g, *int y) : bool unsafe {
        if ref b.get(1) == 0 { return false; }
        let range = match g[0].mult {
            1 => 256,
            2 => 128,
            3 => 86,
            _ => 64,
        };
        let rb = ilog(range) - 1;
        y[0] = ref b.get(rb);
        y[1] = ref b.get(rb);
        var off = 2;
        for j in 0..g[0].partitions {
            let pc = g[0].partClass[j];
            let cdim = g[0].classDim[pc];
            let cbits = g[0].classSub[pc];
            let csub = (1 << cbits) - 1;
            var cval = 0;
            if cbits != 0 {
                let mb = self.books[g[0].classMaster[pc]];
                cval = mb.decode(ref b);
            }
            for k in 0..cdim {
                let book = g[0].subBooks[pc * 8 + (cval & csub)];
                cval = cval >> cbits;
                if book >= 0 {
                    let bk = self.books[book];
                    y[off] = bk.decode(ref b);
                } else {
                    y[off] = 0;
                }
                off += 1;
            }
        }
        if b.ended() { return false; }
        var [288]bool step2;
        step2[0] = true;
        step2[1] = true;
        let xs = g[0].xlist.asSlice();
        for j in 2..g[0].values {
            let lo = g[0].low[j];
            let hi = g[0].high[j];
            let pred = predictPoint(xs[j], xs[lo], xs[hi], y[lo], y[hi]);
            let v = y[j];
            let highroom = range - pred;
            let lowroom = pred;
            let room = highroom < lowroom ? highroom * 2 : lowroom * 2;
            if v != 0 {
                step2[lo] = true;
                step2[hi] = true;
                step2[j] = true;
                if v >= room {
                    y[j] = highroom > lowroom ? v - lowroom + pred : pred - v + highroom - 1;
                } else {
                    y[j] = (v & 1) != 0 ? pred - ((v + 1) >> 1) : pred + (v >> 1);
                }
            } else {
                step2[j] = false;
                y[j] = pred;
            }
        }
        for j in 0..g[0].values {
            if !step2[j] { y[j] = -1; }
        }
        true
    }

    priv fn decodeResidue(ref self, ref VBits b, int rn, view List<int> chans, view List<bool> skip, int n) unsafe {
        let r = self.residues.slot(rn);
        let ch = chans.len();
        let c = mem.cast<f32>(self.chan.asSlice().data());
        for i in 0..ch {
            if !skip[i] {
                let t = mem.offset(c, chans[i] * self.bs1);
                for j in 0..n { t[j] = 0.0; }
            }
        }
        let kind = r[0].kind;
        let cbook = self.books[r[0].classbook];
        let classwords = cbook.dim;
        let actual = kind == 2 ? n * ch : n;
        let begin = min(r[0].begin, actual);
        let end = min(r[0].end, actual);
        let partSize = r[0].partSize;
        let partRead = (end - begin) / partSize;
        let cd = mem.cast<int>(r[0].classdata.asSlice().data());
        let rbooks = mem.cast<int>(r[0].books.asSlice().data());
        // per channel and partition: the partition's class
        let need = ch * (partRead + classwords);
        while self.classScratch.len() < need { ref self.classScratch.push(0); }
        let cls = mem.cast<int>(self.classScratch.asSlice().data());
        let stride = partRead + classwords;
        if kind == 2 && ch != 1 {
            var any = false;
            for j in 0..ch {
                if !skip[j] { any = true; }
            }
            if !any { return; }
            for pass in 0..8 {
                var pcount = 0;
                while pcount < partRead {
                    if pass == 0 {
                        let q = cbook.decode(ref b);
                        if q < 0 { return; }
                        for i in 0..classwords { cls[pcount + i] = cd[q * classwords + i]; }
                    }
                    var i = 0;
                    while i < classwords && pcount < partRead {
                        let z = begin + pcount * partSize;
                        let bk = rbooks[cls[pcount] * 8 + pass];
                        if bk >= 0 {
                            let book = self.books[bk];
                            if !vqInterleaved(ref b, book, c, self.bs1, chans, skip, z, partSize, n) { return; }
                        }
                        i += 1;
                        pcount += 1;
                    }
                }
            }
            return;
        }
        for pass in 0..8 {
            var pcount = 0;
            while pcount < partRead {
                if pass == 0 {
                    for j in 0..ch {
                        if !skip[j] {
                            let q = cbook.decode(ref b);
                            if q < 0 { return; }
                            for i in 0..classwords { cls[j * stride + pcount + i] = cd[q * classwords + i]; }
                        }
                    }
                }
                var i = 0;
                while i < classwords && pcount < partRead {
                    for j in 0..ch {
                        if !skip[j] {
                            let bk = rbooks[cls[j * stride + pcount] * 8 + pass];
                            if bk >= 0 {
                                let book = self.books[bk];
                                let t = mem.offset(c, chans[j] * self.bs1);
                                let off = begin + pcount * partSize;
                                if !vqPartition(ref b, book, t, off, partSize, kind) { return; }
                            }
                        }
                    }
                    i += 1;
                    pcount += 1;
                }
            }
        }
    }

    // imdct turns buf's n/2 spectral values into n samples, in place
    // (stb_vorbis's fast inverse MDCT).
    priv fn imdct(ref self, *f32 buffer, int n, bool long) unsafe {
        let n2 = n >> 1;
        let n4 = n >> 2;
        let n8 = n >> 3;
        let buf2 = mem.cast<f32>(self.tmp.asSlice().data());
        let a = long ? mem.cast<f32>(self.a1.asSlice().data()) : mem.cast<f32>(self.a0.asSlice().data());
        let bb = long ? mem.cast<f32>(self.b1.asSlice().data()) : mem.cast<f32>(self.b0.asSlice().data());
        let cc = long ? mem.cast<f32>(self.c1.asSlice().data()) : mem.cast<f32>(self.c0.asSlice().data());
        let rev = long ? mem.cast<int>(self.rev1.asSlice().data()) : mem.cast<int>(self.rev0.asSlice().data());
        // step 1
        var d = n2 - 2;
        var aa = 0;
        var e = 0;
        while e != n2 {
            buf2[d + 1] = buffer[e] * a[aa] - buffer[e + 2] * a[aa + 1];
            buf2[d] = buffer[e] * a[aa + 1] + buffer[e + 2] * a[aa];
            d -= 2;
            aa += 2;
            e += 4;
        }
        e = n2 - 3;
        while d >= 0 {
            buf2[d + 1] = -buffer[e + 2] * a[aa] - -buffer[e] * a[aa + 1];
            buf2[d] = -buffer[e + 2] * a[aa + 1] + -buffer[e] * a[aa];
            d -= 2;
            aa += 2;
            e -= 4;
        }
        // step 2
        let u = buffer;
        let v = buf2;
        {
            var ai = n2 - 8;
            var e0 = n4;
            var e1 = 0;
            var d0 = n4;
            var d1 = 0;
            while ai >= 0 {
                var v41 = v[e0 + 1] - v[e1 + 1];
                var v40 = v[e0] - v[e1];
                u[d0 + 1] = v[e0 + 1] + v[e1 + 1];
                u[d0] = v[e0] + v[e1];
                u[d1 + 1] = v41 * a[ai + 4] - v40 * a[ai + 5];
                u[d1] = v40 * a[ai + 4] + v41 * a[ai + 5];
                v41 = v[e0 + 3] - v[e1 + 3];
                v40 = v[e0 + 2] - v[e1 + 2];
                u[d0 + 3] = v[e0 + 3] + v[e1 + 3];
                u[d0 + 2] = v[e0 + 2] + v[e1 + 2];
                u[d1 + 3] = v41 * a[ai] - v40 * a[ai + 1];
                u[d1 + 2] = v40 * a[ai] + v41 * a[ai + 1];
                ai -= 8;
                d0 += 4;
                d1 += 4;
                e0 += 4;
                e1 += 4;
            }
        }
        // step 3
        let ld = ilog(n) - 1;
        imdctIter0(n >> 4, u, n2 - 1 - n4 * 0, -(n >> 3), a);
        imdctIter0(n >> 4, u, n2 - 1 - n4 * 1, -(n >> 3), a);
        imdctInnerR(n >> 5, u, n2 - 1 - n8 * 0, -(n >> 4), a, 16);
        imdctInnerR(n >> 5, u, n2 - 1 - n8 * 1, -(n >> 4), a, 16);
        imdctInnerR(n >> 5, u, n2 - 1 - n8 * 2, -(n >> 4), a, 16);
        imdctInnerR(n >> 5, u, n2 - 1 - n8 * 3, -(n >> 4), a, 16);
        var l = 2;
        while l < (ld - 3) >> 1 {
            let k0 = n >> (l + 2);
            let k02 = k0 >> 1;
            let lim = 1 << (l + 1);
            for i in 0..lim { imdctInnerR(n >> (l + 4), u, n2 - 1 - k0 * i, -k02, a, 1 << (l + 3)); }
            l += 1;
        }
        while l < ld - 6 {
            let k0 = n >> (l + 2);
            let k1 = 1 << (l + 3);
            let k02 = k0 >> 1;
            let rlim = n >> (l + 6);
            let lim = 1 << (l + 1);
            var a0 = a;
            var ioff = n2 - 1;
            var r = rlim;
            while r > 0 {
                imdctInnerS(lim, u, ioff, -k02, a0, k1, k0);
                a0 = mem.offset(a0, k1 * 4);
                ioff -= 8;
                r -= 1;
            }
            l += 1;
        }
        imdctLd654(n >> 5, u, n2 - 1, a, n);
        // step 4: bit reversal
        {
            var d0 = n4 - 4;
            var d1 = n2 - 4;
            var br = 0;
            while d0 >= 0 {
                var k4 = rev[br];
                v[d1 + 3] = u[k4];
                v[d1 + 2] = u[k4 + 1];
                v[d0 + 3] = u[k4 + 2];
                v[d0 + 2] = u[k4 + 3];
                k4 = rev[br + 1];
                v[d1 + 1] = u[k4];
                v[d1] = u[k4 + 1];
                v[d0 + 1] = u[k4 + 2];
                v[d0] = u[k4 + 3];
                d0 -= 4;
                d1 -= 4;
                br += 2;
            }
        }
        // step 7
        {
            var ci = 0;
            var dd = 0;
            var ee = n2 - 4;
            while dd < ee {
                var a02 = v[dd] - v[ee + 2];
                var a11 = v[dd + 1] + v[ee + 3];
                var b0 = cc[ci + 1] * a02 + cc[ci] * a11;
                var b1 = cc[ci + 1] * a11 - cc[ci] * a02;
                var b2 = v[dd] + v[ee + 2];
                var b3 = v[dd + 1] - v[ee + 3];
                v[dd] = b2 + b0;
                v[dd + 1] = b3 + b1;
                v[ee + 2] = b2 - b0;
                v[ee + 3] = b1 - b3;
                a02 = v[dd + 2] - v[ee];
                a11 = v[dd + 3] + v[ee + 1];
                b0 = cc[ci + 3] * a02 + cc[ci + 2] * a11;
                b1 = cc[ci + 3] * a11 - cc[ci + 2] * a02;
                b2 = v[dd + 2] + v[ee];
                b3 = v[dd + 3] - v[ee + 1];
                v[dd + 2] = b2 + b0;
                v[dd + 3] = b3 + b1;
                v[ee] = b2 - b0;
                v[ee + 1] = b1 - b3;
                ci += 4;
                dd += 4;
                ee -= 4;
            }
        }
        // step 8 and the output
        {
            var bi = n2 - 8;
            var ei = n2 - 8;
            var d0 = 0;
            var d1 = n2 - 4;
            var d2 = n2;
            var d3 = n - 4;
            while ei >= 0 {
                var p3 = v[ei + 6] * bb[bi + 7] - v[ei + 7] * bb[bi + 6];
                var p2 = -v[ei + 6] * bb[bi + 6] - v[ei + 7] * bb[bi + 7];
                buffer[d0] = p3;
                buffer[d1 + 3] = -p3;
                buffer[d2] = p2;
                buffer[d3 + 3] = p2;
                var p1 = v[ei + 4] * bb[bi + 5] - v[ei + 5] * bb[bi + 4];
                var p0 = -v[ei + 4] * bb[bi + 4] - v[ei + 5] * bb[bi + 5];
                buffer[d0 + 1] = p1;
                buffer[d1 + 2] = -p1;
                buffer[d2 + 1] = p0;
                buffer[d3 + 2] = p0;
                p3 = v[ei + 2] * bb[bi + 3] - v[ei + 3] * bb[bi + 2];
                p2 = -v[ei + 2] * bb[bi + 2] - v[ei + 3] * bb[bi + 3];
                buffer[d0 + 2] = p3;
                buffer[d1 + 1] = -p3;
                buffer[d2 + 2] = p2;
                buffer[d3 + 1] = p2;
                p1 = v[ei] * bb[bi + 1] - v[ei + 1] * bb[bi];
                p0 = -v[ei] * bb[bi] - v[ei + 1] * bb[bi + 1];
                buffer[d0 + 3] = p1;
                buffer[d1] = -p1;
                buffer[d2 + 3] = p0;
                buffer[d3] = p0;
                bi -= 8;
                ei -= 8;
                d0 += 4;
                d2 += 4;
                d1 -= 4;
                d3 -= 4;
            }
        }
    }
}

fn predictPoint(int x, int x0, int x1, int y0, int y1) : int {
    let dy = y1 - y0;
    let adx = x1 - x0;
    let err = dy.abs() * (x - x0);
    let off = err / adx;
    dy < 0 ? y0 - off : y0 + off
}

// drawFloor multiplies target[0..n) by the floor curve through y.
fn drawFloor(*VFloor g, *int y, *f32 target, int n) unsafe {
    var lx = 0;
    var ly = y[0] * g[0].mult;
    for q in 1..g[0].values {
        let j = g[0].order[q];
        if y[j] >= 0 {
            let hy = y[j] * g[0].mult;
            let hx = g[0].xlist[j];
            if lx != hx { drawLine(target, lx, ly, hx, hy, n); }
            lx = hx;
            ly = hy;
        }
    }
    if lx < n {
        let v = VORBIS_INVERSE_DB[ly & 255];
        for j in lx..n { target[j] *= v; }
    }
}

fn drawLine(*f32 out, int x0, int y0, int x1in, int y1, int n) unsafe {
    let dy = y1 - y0;
    let adx = x1in - x0;
    var ady = dy.abs();
    let base = dy / adx;
    let sy = dy < 0 ? base - 1 : base + 1;
    ady -= base.abs() * adx;
    var x1 = x1in;
    if x1 > n { x1 = n; }
    var x = x0;
    var yy = y0;
    var err = 0;
    if x < x1 {
        out[x] *= VORBIS_INVERSE_DB[yy & 255];
        x += 1;
        while x < x1 {
            err += ady;
            if err >= adx {
                err -= adx;
                yy += sy;
            } else {
                yy += base;
            }
            out[x] *= VORBIS_INVERSE_DB[yy & 255];
            x += 1;
        }
    }
}

// vqPartition adds a residue 0 or 1 partition of n values at target[off..).
fn vqPartition(ref VBits b, view Shared<VBook> book, *f32 target, int off, int n, int kind) : bool unsafe {
    let dim = book.dim;
    if book.lookup == 0 || dim == 0 { return false; }
    let vq = mem.cast<f32>(book.vq.asSlice().data());
    if kind == 0 {
        let step = n / dim;
        for k in 0..step {
            let z = book.decode(ref b);
            if z < 0 { return false; }
            for i in 0..dim { target[off + k + i * step] += vq[z * dim + i]; }
        }
        return true;
    }
    var k = 0;
    var o = off;
    while k < n {
        let z = book.decode(ref b);
        if z < 0 { return false; }
        let len = min(dim, n - k);
        for i in 0..len { target[o + i] += vq[z * dim + i]; }
        k += dim;
        o += dim;
    }
    true
}

// vqInterleaved adds a residue 2 partition: n values from position z of
// the channels interleaved.
fn vqInterleaved(ref VBits b, view Shared<VBook> book, *f32 c, int stride, view List<int> chans, view List<bool> skip, int z, int n, int len) : bool unsafe {
    let dim = book.dim;
    if book.lookup == 0 || dim == 0 { return false; }
    let vq = mem.cast<f32>(book.vq.asSlice().data());
    let ch = chans.len();
    var ci = z % ch;
    var pi = z / ch;
    var left = n;
    while left > 0 {
        let q = book.decode(ref b);
        if q < 0 { return false; }
        var eff = dim;
        if ci + pi * ch + eff > len * ch { eff = len * ch - (pi * ch + ci); }
        for i in 0..eff {
            if !skip[ci] {
                let t = mem.offset(c, chans[ci] * stride);
                t[pi] += vq[q * dim + i];
            }
            ci += 1;
            if ci == ch {
                ci = 0;
                pi += 1;
            }
        }
        left -= eff;
        if eff <= 0 { return false; }
    }
    true
}

// ---------------------------------------------------------------- the IMDCT's steps

fn imdctIter0(int n, *f32 e, int ioff, int koff, *f32 a0) unsafe {
    var ee0 = ioff;
    var ee2 = ioff + koff;
    var a = 0;
    var i = n >> 2;
    while i > 0 {
        for s in 0..4 {
            let o = -2 * s;
            let k00 = e[ee0 + o] - e[ee2 + o];
            let k01 = e[ee0 + o - 1] - e[ee2 + o - 1];
            e[ee0 + o] += e[ee2 + o];
            e[ee0 + o - 1] += e[ee2 + o - 1];
            e[ee2 + o] = k00 * a0[a] - k01 * a0[a + 1];
            e[ee2 + o - 1] = k01 * a0[a] + k00 * a0[a + 1];
            a += 8;
        }
        ee0 -= 8;
        ee2 -= 8;
        i -= 1;
    }
}

fn imdctInnerR(int lim, *f32 e, int d0, int koff, *f32 a0, int k1) unsafe {
    var e0 = d0;
    var e2 = d0 + koff;
    var a = 0;
    var i = lim >> 2;
    while i > 0 {
        for s in 0..4 {
            let o = -2 * s;
            let k00 = e[e0 + o] - e[e2 + o];
            let k01 = e[e0 + o - 1] - e[e2 + o - 1];
            e[e0 + o] += e[e2 + o];
            e[e0 + o - 1] += e[e2 + o - 1];
            e[e2 + o] = k00 * a0[a] - k01 * a0[a + 1];
            e[e2 + o - 1] = k01 * a0[a] + k00 * a0[a + 1];
            a += k1;
        }
        e0 -= 8;
        e2 -= 8;
        i -= 1;
    }
}

fn imdctInnerS(int n, *f32 e, int ioff, int koff, *f32 a, int aoff, int k0) unsafe {
    var [8]f32 aa;
    for s in 0..4 {
        aa[2 * s] = a[aoff * s];
        aa[2 * s + 1] = a[aoff * s + 1];
    }
    var ee0 = ioff;
    var ee2 = ioff + koff;
    var i = n;
    while i > 0 {
        for s in 0..4 {
            let o = -2 * s;
            let k00 = e[ee0 + o] - e[ee2 + o];
            let k11 = e[ee0 + o - 1] - e[ee2 + o - 1];
            e[ee0 + o] = e[ee0 + o] + e[ee2 + o];
            e[ee0 + o - 1] = e[ee0 + o - 1] + e[ee2 + o - 1];
            e[ee2 + o] = k00 * aa[2 * s] - k11 * aa[2 * s + 1];
            e[ee2 + o - 1] = k11 * aa[2 * s] + k00 * aa[2 * s + 1];
        }
        ee0 -= k0;
        ee2 -= k0;
        i -= 1;
    }
}

fn iter54(*f32 e, int z) unsafe {
    let k00 = e[z] - e[z - 4];
    let y0 = e[z] + e[z - 4];
    let y2 = e[z - 2] + e[z - 6];
    let k22 = e[z - 2] - e[z - 6];
    e[z] = y0 + y2;
    e[z - 2] = y0 - y2;
    let k33 = e[z - 3] - e[z - 7];
    e[z - 4] = k00 + k33;
    e[z - 6] = k00 - k33;
    let k11 = e[z - 1] - e[z - 5];
    let y1 = e[z - 1] + e[z - 5];
    let y3 = e[z - 3] + e[z - 7];
    e[z - 1] = y1 + y3;
    e[z - 3] = y1 - y3;
    e[z - 5] = k11 - k22;
    e[z - 7] = k11 + k22;
}

fn imdctLd654(int n, *f32 e, int ioff, *f32 a, int baseN) unsafe {
    let a2 = a[baseN >> 3];
    var z = ioff;
    let base = z - 16 * n;
    while z > base {
        var k00 = e[z] - e[z - 8];
        var k11 = e[z - 1] - e[z - 9];
        var l00 = e[z - 2] - e[z - 10];
        var l11 = e[z - 3] - e[z - 11];
        e[z] = e[z] + e[z - 8];
        e[z - 1] = e[z - 1] + e[z - 9];
        e[z - 2] = e[z - 2] + e[z - 10];
        e[z - 3] = e[z - 3] + e[z - 11];
        e[z - 8] = k00;
        e[z - 9] = k11;
        e[z - 10] = (l00 + l11) * a2;
        e[z - 11] = (l11 - l00) * a2;
        k00 = e[z - 4] - e[z - 12];
        k11 = e[z - 5] - e[z - 13];
        l00 = e[z - 6] - e[z - 14];
        l11 = e[z - 7] - e[z - 15];
        e[z - 4] = e[z - 4] + e[z - 12];
        e[z - 5] = e[z - 5] + e[z - 13];
        e[z - 6] = e[z - 6] + e[z - 14];
        e[z - 7] = e[z - 7] + e[z - 15];
        e[z - 12] = k11;
        e[z - 13] = -k00;
        e[z - 14] = (l11 - l00) * a2;
        e[z - 15] = (l00 + l11) * -a2;
        iter54(e, z);
        iter54(e, z - 8);
        z -= 16;
    }
}

// decodeVorbis decodes an Ogg Vorbis file's bytes.
fn decodeVorbis(view List<u8> bytes) : Sound ! AudioError {
    var d = vorbisOpen(bytes)?;
    ref d.readAll()
}

// the floor's dB scale, from the specification
const [256]f32 VORBIS_INVERSE_DB = [
    1.0649863e-07, 1.1341951e-07, 1.2079015e-07, 1.2863978e-07, 1.3699951e-07, 1.4590251e-07,
    1.5538408e-07, 1.6548181e-07, 1.7623575e-07, 1.8768855e-07, 1.9988561e-07, 2.1287530e-07,
    2.2670913e-07, 2.4144197e-07, 2.5713223e-07, 2.7384213e-07, 2.9163793e-07, 3.1059021e-07,
    3.3077411e-07, 3.5226968e-07, 3.7516214e-07, 3.9954229e-07, 4.2550680e-07, 4.5315863e-07,
    4.8260743e-07, 5.1396998e-07, 5.4737065e-07, 5.8294187e-07, 6.2082472e-07, 6.6116941e-07,
    7.0413592e-07, 7.4989464e-07, 7.9862701e-07, 8.5052630e-07, 9.0579828e-07, 9.6466216e-07,
    1.0273513e-06, 1.0941144e-06, 1.1652161e-06, 1.2409384e-06, 1.3215816e-06, 1.4074654e-06,
    1.4989305e-06, 1.5963394e-06, 1.7000785e-06, 1.8105592e-06, 1.9282195e-06, 2.0535261e-06,
    2.1869758e-06, 2.3290978e-06, 2.4804557e-06, 2.6416497e-06, 2.8133190e-06, 2.9961443e-06,
    3.1908506e-06, 3.3982101e-06, 3.6190449e-06, 3.8542308e-06, 4.1047004e-06, 4.3714470e-06,
    4.6555282e-06, 4.9580707e-06, 5.2802740e-06, 5.6234160e-06, 5.9888572e-06, 6.3780469e-06,
    6.7925283e-06, 7.2339451e-06, 7.7040476e-06, 8.2047000e-06, 8.7378876e-06, 9.3057248e-06,
    9.9104632e-06, 1.0554501e-05, 1.1240392e-05, 1.1970856e-05, 1.2748789e-05, 1.3577278e-05,
    1.4459606e-05, 1.5399272e-05, 1.6400004e-05, 1.7465768e-05, 1.8600792e-05, 1.9809576e-05,
    2.1096914e-05, 2.2467911e-05, 2.3928002e-05, 2.5482978e-05, 2.7139006e-05, 2.8902651e-05,
    3.0780908e-05, 3.2781225e-05, 3.4911534e-05, 3.7180282e-05, 3.9596466e-05, 4.2169667e-05,
    4.4910090e-05, 4.7828601e-05, 5.0936773e-05, 5.4246931e-05, 5.7772202e-05, 6.1526565e-05,
    6.5524908e-05, 6.9783085e-05, 7.4317983e-05, 7.9147585e-05, 8.4291040e-05, 8.9768747e-05,
    9.5602426e-05, 0.00010181521, 0.00010843174, 0.00011547824, 0.00012298267, 0.00013097477,
    0.00013948625, 0.00014855085, 0.00015820453, 0.00016848555, 0.00017943469, 0.00019109536,
    0.00020351382, 0.00021673929, 0.00023082423, 0.00024582449, 0.00026179955, 0.00027881276,
    0.00029693158, 0.00031622787, 0.00033677814, 0.00035866388, 0.00038197188, 0.00040679456,
    0.00043323036, 0.00046138411, 0.00049136745, 0.00052329927, 0.00055730621, 0.00059352311,
    0.00063209358, 0.00067317058, 0.00071691700, 0.00076350630, 0.00081312324, 0.00086596457,
    0.00092223983, 0.00098217216, 0.0010459992, 0.0011139742, 0.0011863665, 0.0012634633,
    0.0013455702, 0.0014330129, 0.0015261382, 0.0016253153, 0.0017309374, 0.0018434235,
    0.0019632195, 0.0020908006, 0.0022266726, 0.0023713743, 0.0025254795, 0.0026895994,
    0.0028643847, 0.0030505286, 0.0032487691, 0.0034598925, 0.0036847358, 0.0039241906,
    0.0041792066, 0.0044507950, 0.0047400328, 0.0050480668, 0.0053761186, 0.0057254891,
    0.0060975636, 0.0064938176, 0.0069158225, 0.0073652516, 0.0078438871, 0.0083536271,
    0.0088964928, 0.009474637, 0.010090352, 0.010746080, 0.011444421, 0.012188144, 0.012980198,
    0.013823725, 0.014722068, 0.015678791, 0.016697687, 0.017782797, 0.018938423, 0.020169149,
    0.021479854, 0.022875735, 0.024362330, 0.025945531, 0.027631618, 0.029427276, 0.031339626,
    0.033376252, 0.035545228, 0.037855157, 0.040315199, 0.042935108, 0.045725273, 0.048696758,
    0.051861348, 0.055231591, 0.058820850, 0.062643361, 0.066714279, 0.071049749, 0.075666962,
    0.080584227, 0.085821044, 0.091398179, 0.097337747, 0.10366330, 0.11039993, 0.11757434,
    0.12521498, 0.13335215, 0.14201813, 0.15124727, 0.16107617, 0.17154380, 0.18269168, 0.19456402,
    0.20720788, 0.22067342, 0.23501402, 0.25028656, 0.26655159, 0.28387361, 0.30232132, 0.32196786,
    0.34289114, 0.36517414, 0.38890521, 0.41417847, 0.44109412, 0.46975890, 0.50028648, 0.53279791,
    0.56742212, 0.60429640, 0.64356699, 0.68538959, 0.72993007, 0.77736504, 0.82788260, 0.88168307,
    0.9389798, 1.0
];
