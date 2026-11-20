// Deflate: the deflate encoder.
//
// LZ77 over hash chains (three-byte hashes, zlib's chain lengths and lazy
// matching per level) feeds a symbol buffer; each full buffer becomes one
// block, stored, fixed or dynamic Huffman, whichever is smallest.

const WSIZE = 32768;
const WMASK = 32767;
const HASH_BITS = 15;
const HASH_SIZE = 32768;
const MIN_MATCH = 3;
const MAX_MATCH = 258;
const MIN_LOOKAHEAD = 262;    // a match and the next hash need this much ahead
const TOO_FAR = 4096;         // a 3-byte match this far back costs more than literals
const SYM_LIMIT = 16384;      // symbols per block
const NIL = -1073741824;      // an empty hash slot: older than any window

struct Deflate {
    priv int level;
    priv int goodLen;
    priv int maxLazy;
    priv int niceLen;
    priv int maxChain;
    priv bool lazy;
    priv List<i32> head;
    priv List<i32> prev;
    priv int base = 0;           // positions are kept as pos - base
    priv int pos = 0;            // the next position to look at
    priv int blockStart = 0;     // where the current block's bytes start
    priv int blockLen = 0;       // bytes its symbols cover so far
    priv List<u32> syms;
    priv List<int> litFreq;
    priv List<int> distFreq;
    priv bool matchAvail = false;    // lazy: a literal or match at pos - 1 waits
    priv int prevLen = 2;
    priv int prevDist = 0;
    priv u64 acc = 0;            // bit writer
    priv int nacc = 0;
    // per-block scratch
    priv List<u8> litLen;
    priv List<u8> distLen;
    priv List<u16> litCode;
    priv List<u16> distCode;
}

impl Deflate {
    fn new(int level) : Deflate {
        let lv = level < 0 ? 0 : level > 9 ? 9 : level;
        let (good, lz, nice, chain) = levelParams(lv);
        var d = Deflate {
            level: lv, goodLen: good, maxLazy: lz, niceLen: nice, maxChain: chain, lazy: lv >= 4,
            head: List<i32>(), prev: List<i32>(), syms: List<u32>.withCapacity(lv == 0 ? 0 : SYM_LIMIT),
            litFreq: List<int>(), distFreq: List<int>(),
            litLen: List<u8>(), distLen: List<u8>(), litCode: List<u16>(), distCode: List<u16>(),
        };
        if lv > 0 {
            ref d.head.reserve(HASH_SIZE);
            for i in 0..HASH_SIZE { ref d.head.push(i32(NIL)); }
            ref d.prev.reserve(WSIZE);
            for i in 0..WSIZE { ref d.prev.push(i32(NIL)); }
            for i in 0..286 { ref d.litFreq.push(0); }
            for i in 0..30 { ref d.distFreq.push(0); }
        }
        d
    }

    fn position(view self) : int { self.pos }

    // keepFrom is the first position the encoder still needs: the window
    // behind pos, and the current block's bytes (for a stored block).
    fn keepFrom(view self) : int {
        var k = self.pos - WSIZE - 1;
        if self.blockStart < k { k = self.blockStart; }
        // whole windows only: prev is indexed by position mod WSIZE
        k < 0 ? 0 : k & ~WMASK
    }

    // shift moves every position down by s, after the caller moved the
    // bytes (streaming) or to keep positions in i32 (one-shot, base).
    fn shift(ref self, int s, bool moved) unsafe {
        if moved {
            self.pos -= s;
            self.blockStart -= s;
        } else {
            self.base += s;
        }
        if self.level == 0 { return; }
        let h = self.head.asSlice().data();
        for i in 0..HASH_SIZE {
            let v = int(h[i]);
            h[i] = v - s < 0 ? i32(NIL) : i32(v - s);
        }
        let p = self.prev.asSlice().data();
        for i in 0..WSIZE {
            let v = int(p[i]);
            p[i] = v - s < 0 ? i32(NIL) : i32(v - s);
        }
    }

    // run compresses src[pos..end) into out. Without flush it stops
    // MIN_LOOKAHEAD short of end, since later input may extend a match;
    // with flush it compresses everything and ends the stream.
    fn run(ref self, *u8 src, int end, bool flush, ref Buf out) unsafe {
        if self.level == 0 {
            ref self.runStored(src, end, flush, ref out);
            return;
        }
        let limit = flush ? end : end - MIN_LOOKAHEAD;
        if self.lazy {
            ref self.runLazy(src, end, limit, ref out);
        } else {
            ref self.runFast(src, end, limit, ref out);
        }
        if flush {
            if self.matchAvail {
                ref self.literal(src[self.pos - 1]);
                self.matchAvail = false;
            }
            ref self.flushBlock(src, true, ref out);
        }
        // one-shot input past 2^29 bytes: rebase so positions fit in i32
        if self.pos - self.base > 536870912 && !flush {
            ref self.shift((self.pos - WSIZE - 1 - self.base) & ~WMASK, false);
        }
    }

    priv fn runStored(ref self, *u8 src, int end, bool flush, ref Buf out) unsafe {
        while end - self.pos > 65535 || (!flush && end - self.pos == 65535) {
            ref self.storedBlock(src, self.pos, 65535, false, ref out);
            self.pos += 65535;
        }
        if flush {
            ref self.storedBlock(src, self.pos, end - self.pos, true, ref out);
            self.pos = end;
            ref self.alignOut(ref out);
        }
        self.blockStart = self.pos;
    }

    priv fn insert(ref self, *u8 src, int p) : int unsafe {
        let h = int(((u32(src[p]) << 16 | u32(src[p + 1]) << 8 | u32(src[p + 2])) * 0x9E3779B1) >> (32 - HASH_BITS));
        let hp = self.head.asSlice().data();
        let old = int(hp[h]) + self.base;
        self.prev.asSlice().data()[p & WMASK] = hp[h];
        hp[h] = i32(p - self.base);
        old
    }

    // longest finds the longest match for p, starting from candidate cand,
    // better than best; it returns (length, distance).
    priv fn longest(view self, *u8 src, int p, int cand0, int best0, int end) : (int, int) unsafe {
        var chain = self.maxChain;
        if best0 >= self.goodLen { chain = chain >> 2; }
        var maxLen = end - p;
        if maxLen > MAX_MATCH { maxLen = MAX_MATCH; }
        var nice = self.niceLen;
        if nice > maxLen { nice = maxLen; }
        let stop = p - WSIZE;
        let pv = self.prev.asSlice().data();
        var best = best0;
        var dist = 0;
        var cand = cand0;
        if best >= maxLen { return (best, 0); }
        let base = self.base;
        // a candidate must match the first two bytes and the two around
        // the best length so far before it is measured
        let start = load16le(src, p);
        var tail = load16le(src, p + best - 1);
        while cand > stop && chain > 0 {
            if load16le(src, cand + best - 1) == tail && load16le(src, cand) == start {
                let len = matchLength(src, cand, p, maxLen);
                if len > best {
                    best = len;
                    dist = p - cand;
                    if len >= nice { break; }
                    tail = load16le(src, p + best - 1);
                }
            }
            cand = int(pv[cand & WMASK]) + base;
            chain -= 1;
        }
        (best, dist)
    }

    // runFast is greedy matching (levels 1-3, zlib's deflate_fast).
    priv fn runFast(ref self, *u8 src, int end, int limit, ref Buf out) unsafe {
        var p = self.pos;
        while p < limit {
            var len = 0;
            var dist = 0;
            if p + MIN_MATCH <= end {
                let cand = ref self.insert(src, p);
                if cand > p - WSIZE {
                    let m = self.longest(src, p, cand, MIN_MATCH - 1, end);
                    len = m.0;
                    dist = m.1;
                }
            }
            if len >= MIN_MATCH && dist > 0 {
                ref self.addMatch(len, dist);
                if len <= self.maxLazy {
                    let stop = p + len;
                    p += 1;
                    while p < stop {
                        if p + MIN_MATCH <= end { ref self.insert(src, p); }
                        p += 1;
                    }
                } else {
                    p += len;
                }
            } else {
                ref self.literal(src[p]);
                p += 1;
            }
            if self.syms.len >= SYM_LIMIT {
                self.pos = p;
                ref self.flushBlock(src, false, ref out);
            }
        }
        self.pos = p;
    }

    // runLazy takes a match only if the next position has no longer one
    // (levels 4-9, zlib's deflate_slow).
    priv fn runLazy(ref self, *u8 src, int end, int limit, ref Buf out) unsafe {
        var p = self.pos;
        while p < limit {
            var cand = NIL;
            if p + MIN_MATCH <= end { cand = ref self.insert(src, p); }
            let pl = self.prevLen;
            let pd = self.prevDist;
            var len = MIN_MATCH - 1;
            var dist = 0;
            if cand > p - WSIZE && pl < self.maxLazy {
                let m = self.longest(src, p, cand, pl, end);
                len = m.0;
                dist = m.1;
                if dist == 0 || (len == MIN_MATCH && dist > TOO_FAR) { len = MIN_MATCH - 1; }
            }
            if pl >= MIN_MATCH && len <= pl {
                // the match at p - 1 wins
                ref self.addMatch(pl, pd);
                let stop = p - 1 + pl;
                p += 1;
                while p < stop {
                    if p + MIN_MATCH <= end { ref self.insert(src, p); }
                    p += 1;
                }
                self.matchAvail = false;
                self.prevLen = MIN_MATCH - 1;
                self.prevDist = 0;
            } else {
                if self.matchAvail { ref self.literal(src[p - 1]); }
                self.matchAvail = true;
                self.prevLen = len;
                self.prevDist = dist;
                p += 1;
            }
            if self.syms.len >= SYM_LIMIT {
                self.pos = p;
                ref self.flushBlock(src, false, ref out);
            }
        }
        self.pos = p;
    }

    priv fn literal(ref self, u8 b) unsafe {
        ref self.syms.push(u32(b));
        self.litFreq.asSlice().data()[int(b)] += 1;
        self.blockLen += 1;
    }

    priv fn addMatch(ref self, int len, int dist) unsafe {
        let t = codes();
        ref self.syms.push(0x80000000 | u32((len - MIN_MATCH) << 16) | u32(dist));
        self.litFreq.asSlice().data()[257 + int(t[0].lenCode[len - MIN_MATCH])] += 1;
        self.distFreq.asSlice().data()[distCodeOf(t, dist)] += 1;
        self.blockLen += len;
    }

    // ---------------------------------------------------------------- bits

    fn putBits(ref self, ref Buf out, u64 v, int n) unsafe {
        self.acc |= v << u64(self.nacc);
        self.nacc += n;
        if self.nacc >= 32 {
            ref out.push(u8.wrap(self.acc));
            ref out.push(u8.wrap(self.acc >> 8));
            ref out.push(u8.wrap(self.acc >> 16));
            ref out.push(u8.wrap(self.acc >> 24));
            self.acc = self.acc >> 32;
            self.nacc -= 32;
        }
    }

    // alignOut flushes the bit writer to a byte boundary.
    fn alignOut(ref self, ref Buf out) unsafe {
        while self.nacc > 0 {
            ref out.push(u8.wrap(self.acc));
            self.acc = self.acc >> 8;
            self.nacc -= 8;
        }
        self.acc = 0;
        self.nacc = 0;
    }

    priv fn storedBlock(ref self, *u8 src, int from, int len, bool last, ref Buf out) unsafe {
        ref self.putBits(ref out, last ? 1 : 0, 3);
        ref self.alignOut(ref out);
        ref out.push(u8.wrap(len));
        ref out.push(u8.wrap(len >> 8));
        ref out.push(u8.wrap(~len));
        ref out.push(u8.wrap(~len >> 8));
        ref out.write(mem.offset(src, from), len);
    }

    // ---------------------------------------------------------------- blocks

    // flushBlock writes the buffered symbols as one block.
    priv fn flushBlock(ref self, *u8 src, bool last, ref Buf out) unsafe {
        let t = codes();
        let lf = self.litFreq.asSlice().data();
        let df = self.distFreq.asSlice().data();
        lf[256] = 1;
        ref self.litLen.clear();
        ref self.distLen.clear();
        // 288: fixed codes count the two unused symbols too
        for i in 0..288 { ref self.litLen.push(0); }
        for i in 0..30 { ref self.distLen.push(0); }
        let ll = self.litLen.asSlice().data();
        let dl = self.distLen.asSlice().data();
        buildLengths(lf, 286, 15, ll);
        buildLengths(df, 30, 15, dl);

        // the cost of each kind of block, in bits
        var extraBits = 0;
        var dynData = 0;
        var fixData = 0;
        for i in 0..286 {
            let f = lf[i];
            if f == 0 { continue; }
            dynData += f * int(ll[i]);
            fixData += f * (i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8);
            if i >= 257 { extraBits += f * int(t[0].lenExtra[i - 257]); }
        }
        for i in 0..30 {
            let f = df[i];
            if f == 0 { continue; }
            dynData += f * int(dl[i]);
            fixData += f * 5;
            extraBits += f * int(t[0].distExtra[i]);
        }
        var hlit = 286;
        while hlit > 257 && ll[hlit - 1] == 0 { hlit -= 1; }
        var hdist = 30;
        while hdist > 1 && dl[hdist - 1] == 0 { hdist -= 1; }
        var header = Header.new();
        ref header.plan(ll, hlit, dl, hdist);
        let dynBits = 3 + header.bits + dynData + extraBits;
        let fixBits = 3 + fixData + extraBits;
        let storedBits = (self.blockLen / 65535 + 1) * 40 + self.blockLen * 8 + 7;

        ref out.reserve(dynBits / 8 + 64);
        if storedBits <= dynBits && storedBits <= fixBits {
            var from = self.blockStart;
            var left = self.blockLen;
            while left > 65535 {
                ref self.storedBlock(src, from, 65535, false, ref out);
                from += 65535;
                left -= 65535;
            }
            ref self.storedBlock(src, from, left, last, ref out);
        } else if fixBits <= dynBits {
            ref self.putBits(ref out, last ? 3 : 2, 3);
            for i in 0..288 { ll[i] = u8(i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8); }
            for i in 0..30 { dl[i] = 5; }
            ref self.writeSymbols(ref out, 288, 30);
        } else {
            ref self.putBits(ref out, last ? 5 : 4, 3);
            ref header.write(ref self, ref out, ll, hlit, dl, hdist);
            ref self.writeSymbols(ref out, 286, 30);
        }
        if last { ref self.alignOut(ref out); }

        ref self.syms.clear();
        for i in 0..286 { lf[i] = 0; }
        for i in 0..30 { df[i] = 0; }
        self.blockStart += self.blockLen;
        self.blockLen = 0;
    }

    // writeSymbols writes the block's symbols with the codes for litLen
    // and distLen, then the end-of-block code.
    priv fn writeSymbols(ref self, ref Buf out, int nl, int nd) unsafe {
        let t = codes();
        ref self.litCode.clear();
        ref self.distCode.clear();
        for i in 0..nl { ref self.litCode.push(0); }
        for i in 0..nd { ref self.distCode.push(0); }
        let ll = self.litLen.asSlice().data();
        let dl = self.distLen.asSlice().data();
        let lc = self.litCode.asSlice().data();
        let dc = self.distCode.asSlice().data();
        assignCodes(ll, nl, lc);
        assignCodes(dl, nd, dc);
        let syms = self.syms.asSlice().data();
        let n = self.syms.len;
        for k in 0..n {
            let s = syms[k];
            if s < 256 {
                let b = int(s);
                ref self.putBits(ref out, u64(lc[b]), int(ll[b]));
                continue;
            }
            let len = int((s >> 16) & 255);
            let dist = int(s & 0xFFFF);
            let c = int(t[0].lenCode[len]);
            var v = u64(lc[257 + c]);
            var nb = int(ll[257 + c]);
            let le = int(t[0].lenExtra[c]);
            v |= u64(len + MIN_MATCH - int(t[0].lenBase[c])) << u64(nb);
            nb += le;
            ref self.putBits(ref out, v, nb);
            let d = distCodeOf(t, dist);
            v = u64(dc[d]);
            nb = int(dl[d]);
            v |= u64(dist - int(t[0].distBase[d])) << u64(nb);
            nb += int(t[0].distExtra[d]);
            ref self.putBits(ref out, v, nb);
        }
        ref self.putBits(ref out, u64(lc[256]), int(ll[256]));
    }
}

// levelParams is zlib's table: good, lazy (for levels 1-3, the longest
// match whose inner positions are hashed), nice and chain lengths.
fn levelParams(int level) : (int, int, int, int) {
    match level {
        1 => (4, 4, 8, 4),
        2 => (4, 5, 16, 8),
        3 => (4, 6, 32, 32),
        4 => (4, 4, 16, 16),
        5 => (8, 16, 32, 32),
        6 => (8, 16, 128, 128),
        7 => (8, 32, 128, 256),
        8 => (32, 128, 258, 1024),
        9 => (32, 258, 258, 4096),
        _ => (0, 0, 0, 0),
    }
}

// Header plans and writes a dynamic block's code lengths: run-length
// coded with symbols 16-18, themselves Huffman coded.
struct Header {
    List<u8> rle;     // code length symbols
    List<u8> rleExtra;
    List<int> freq;
    List<u8> len;
    List<u16> code;
    int hclen;
    int bits;
}

impl Header {
    fn new() : Header {
        var h = Header { rle: List<u8>(), rleExtra: List<u8>(), freq: List<int>.withCapacity(19), len: List<u8>.withCapacity(19), code: List<u16>.withCapacity(19), hclen: 4, bits: 0 };
        for i in 0..19 {
            ref h.freq.push(0);
            ref h.len.push(0);
            ref h.code.push(0);
        }
        h
    }

    priv fn add(ref self, int sym, int extra) {
        ref self.rle.push(u8(sym));
        ref self.rleExtra.push(u8(extra));
        self.freq[sym] += 1;
    }

    fn plan(ref self, *u8 ll, int hlit, *u8 dl, int hdist) unsafe {
        let total = hlit + hdist;
        var i = 0;
        while i < total {
            let cur = i < hlit ? ll[i] : dl[i - hlit];
            var run = 1;
            while i + run < total && (i + run < hlit ? ll[i + run] : dl[i + run - hlit]) == cur { run += 1; }
            i += run;
            if cur == 0 {
                while run >= 11 {
                    let k = run > 138 ? 138 : run;
                    ref self.add(18, k - 11);
                    run -= k;
                }
                if run >= 3 {
                    ref self.add(17, run - 3);
                    run = 0;
                }
            } else {
                ref self.add(int(cur), 0);
                run -= 1;
                while run >= 3 {
                    let k = run > 6 ? 6 : run;
                    ref self.add(16, k - 3);
                    run -= k;
                }
            }
            while run > 0 {
                ref self.add(int(cur), 0);
                run -= 1;
            }
        }
        buildLengths(self.freq.asSlice().data(), 19, 7, self.len.asSlice().data());
        self.hclen = 19;
        while self.hclen > 4 && self.len[clOrder(self.hclen - 1)] == 0 { self.hclen -= 1; }
        var b = 5 + 5 + 4 + 3 * self.hclen;
        for s in 0..19 { b += self.freq[s] * int(self.len[s]); }
        b += self.freq[16] * 2 + self.freq[17] * 3 + self.freq[18] * 7;
        self.bits = b;
    }

    fn write(ref self, ref Deflate d, ref Buf out, *u8 ll, int hlit, *u8 dl, int hdist) unsafe {
        assignCodes(self.len.asSlice().data(), 19, self.code.asSlice().data());
        ref d.putBits(ref out, u64(hlit - 257), 5);
        ref d.putBits(ref out, u64(hdist - 1), 5);
        ref d.putBits(ref out, u64(self.hclen - 4), 4);
        for i in 0..self.hclen { ref d.putBits(ref out, u64(self.len[clOrder(i)]), 3); }
        for k in 0..self.rle.len {
            let s = int(self.rle[k]);
            ref d.putBits(ref out, u64(self.code[s]), int(self.len[s]));
            if s == 16 { ref d.putBits(ref out, u64(self.rleExtra[k]), 2); }
            if s == 17 { ref d.putBits(ref out, u64(self.rleExtra[k]), 3); }
            if s == 18 { ref d.putBits(ref out, u64(self.rleExtra[k]), 7); }
        }
    }
}

// clOrder is the order code length code lengths are sent in.
fn clOrder(int i) : int {
    i == 0 ? 16 : i == 1 ? 17 : i == 2 ? 18 : i == 3 ? 0 : i % 2 == 0 ? 8 + (i - 4) / 2 : 7 - (i - 5) / 2
}

// assignCodes gives each symbol its canonical code, bit-reversed for
// writing least significant bit first.
fn assignCodes(*u8 lens, int n, *u16 out) unsafe {
    var [16]int count;
    for l in 0..16 { count[l] = 0; }
    for s in 0..n { count[int(lens[s])] += 1; }
    count[0] = 0;
    var [16]int next;
    next[0] = 0;
    var code = 0;
    for l in 1..16 {
        code = (code + count[l - 1]) << 1;
        next[l] = code;
    }
    for s in 0..n {
        let len = int(lens[s]);
        if len == 0 {
            out[s] = 0;
            continue;
        }
        let c = next[len];
        next[len] = c + 1;
        var rev = 0;
        for k in 0..len { rev |= ((c >> k) & 1) << (len - 1 - k); }
        out[s] = u16(rev);
    }
}

// buildLengths sets lens[0..n) to Huffman code lengths for freq, at most
// maxBits long: Moffat and Katajainen's in-place algorithm over the
// symbols sorted by frequency, then lengths over the limit moved up as
// miniz does it. At least two symbols get codes, so the code is complete.
fn buildLengths(*int freq, int n, int maxBits, *u8 lens) unsafe {
    var keys = List<int>.withCapacity(n);
    for s in 0..n {
        lens[s] = 0;
        if freq[s] > 0 { ref keys.push(freq[s] * 512 + s); }
    }
    if keys.len < 2 {
        // a lone symbol still needs a second code beside it
        let s0 = keys.len == 1 ? keys[0] % 512 : 0;
        lens[s0] = 1;
        lens[s0 == 0 ? 1 : 0] = 1;
        return;
    }
    ref keys.sort();
    let m = keys.len;
    var a = List<int>.withCapacity(m);
    for k in keys { ref a.push(k / 512); }
    let w = a.asSlice().data();
    // Moffat-Katajainen: w becomes the code lengths, longest first
    w[0] += w[1];
    var root = 0;
    var leaf = 2;
    var next = 1;
    while next < m - 1 {
        if leaf >= m || w[root] < w[leaf] {
            w[next] = w[root];
            w[root] = next;
            root += 1;
        } else {
            w[next] = w[leaf];
            leaf += 1;
        }
        if leaf >= m || (root < next && w[root] < w[leaf]) {
            w[next] += w[root];
            w[root] = next;
            root += 1;
        } else {
            w[next] += w[leaf];
            leaf += 1;
        }
        next += 1;
    }
    w[m - 2] = 0;
    var j = m - 3;
    while j >= 0 {
        w[j] = w[w[j]] + 1;
        j -= 1;
    }
    var avail = 1;
    var used = 0;
    var depth = 0;
    root = m - 2;
    next = m - 1;
    while avail > 0 {
        while root >= 0 && w[root] == depth {
            used += 1;
            root -= 1;
        }
        while avail > used {
            w[next] = depth;
            next -= 1;
            avail -= 1;
        }
        avail = 2 * used;
        depth += 1;
        used = 0;
    }
    // count codes per length, folding those over maxBits down to it, then
    // lengthen shorter codes until the lengths fit (Kraft sum exactly 1)
    var [33]int num;
    for l in 0..33 { num[l] = 0; }
    for k in 0..m { num[w[k] > 32 ? 32 : w[k]] += 1; }
    for l in (maxBits + 1)..33 {
        num[maxBits] += num[l];
        num[l] = 0;
    }
    var total = 0;
    for l in 1..(maxBits + 1) { total += num[l] << (maxBits - l); }
    while total != (1 << maxBits) {
        num[maxBits] -= 1;
        var l = maxBits - 1;
        while l > 0 {
            if num[l] != 0 {
                num[l] -= 1;
                num[l + 1] += 2;
                break;
            }
            l -= 1;
        }
        total -= 1;
    }
    // least frequent symbols take the longest codes
    var k = 0;
    var l = maxBits;
    while l > 0 {
        var c = num[l];
        while c > 0 {
            lens[keys[k] % 512] = u8(l);
            k += 1;
            c -= 1;
        }
        l -= 1;
    }
}

// matchLength counts equal bytes at a and b, up to max, 8 at a time.
fn matchLength(*u8 src, int a, int b, int max) : int unsafe {
    var k = 0;
    while k + 8 <= max {
        let x = load64le(src, a + k) ^ load64le(src, b + k);
        if x != 0 {
            var y = x;
            while (y & 255) == 0 {
                y = y >> 8;
                k += 1;
            }
            return k;
        }
        k += 8;
    }
    while k < max && src[a + k] == src[b + k] { k += 1; }
    k
}
