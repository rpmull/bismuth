// flate: the DEFLATE compressor of Go's compress/flate (deflate.go,
// huffman_bit_writer.go, huffman_code.go, token.go) for levels 2 to 9, and
// the zlib framing of compress/zlib, ported so that PNG icons compress to
// exactly the bytes Go's image/png writes. The output goes to a byte list.

import util;
import mir.eval;

const LOG_WINDOW_SIZE = 15;
const WINDOW_SIZE = 32768;
const WINDOW_MASK = 32767;
const BASE_MATCH_LENGTH = 3;
const MIN_MATCH_LENGTH = 4;
const MAX_MATCH_LENGTH = 258;
const BASE_MATCH_OFFSET = 1;
const MAX_FLATE_BLOCK_TOKENS = 16384;
const MAX_STORE_BLOCK_SIZE = 65535;
const HASH_BITS = 17;
const HASH_SIZE = 131072;
const HASH_MASK = 131071;
const MAX_HASH_OFFSET = 16777216;
const SKIP_NEVER = 2147483647;
const MAX_INT32 = 2147483647;

const OFFSET_CODE_COUNT = 30;
const END_BLOCK_MARKER = 256;
const LENGTH_CODES_START = 257;
const CODEGEN_CODE_COUNT = 19;
const BAD_CODE = 255;
const BUFFER_FLUSH_SIZE = 240;
const MAX_NUM_LIT = 286;

const LENGTH_SHIFT = 22;
const OFFSET_MASK = 4194303;
const MATCH_TYPE = 1073741824;

fn lengthExtraBits(int i) : int {
    let t = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
    t[i]
}

fn lengthBase(int i) : int {
    let t = [0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16, 20, 24, 28, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 255];
    t[i]
}

fn offsetExtraBits(int i) : int {
    let t = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13];
    t[i]
}

fn offsetBase(int i) : int {
    let t = [0, 1, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64, 96, 128, 192, 256, 384, 512, 768, 1024, 1536, 2048, 3072, 4096, 6144, 8192, 12288, 16384, 24576];
    t[i]
}

fn codegenOrder(int i) : int {
    let t = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];
    t[i]
}

// lengthCode is Go's lengthCodes table: the largest code whose base is at
// most len (len < 256).
fn lengthCode(int len) : int {
    var c = 28;
    while lengthBase(c) > len { c -= 1; }
    c
}

fn offsetCodeSmall(int off) : int {
    var c = 29;
    while offsetBase(c) > off { c -= 1; }
    c
}

fn offsetCode(int off) : int {
    if off < 256 { return offsetCodeSmall(off); }
    if (off >> 7) < 256 { return offsetCodeSmall(off >> 7) + 14; }
    offsetCodeSmall(off >> 14) + 28
}

fn reverseBits(int number, int bitLength) : int {
    let x = (number << (16 - bitLength)) & 65535;
    var r = 0;
    var i = 0;
    while i < 16 {
        if (x >> i) & 1 != 0 { r |= 1 << (15 - i); }
        i += 1;
    }
    r
}

// Huff is a huffmanEncoder: codes (code, len) per symbol.
struct Huff {
    List<int> code;
    List<int> len;
    List<int> bitCount;
}

fn newHuff(int size) : Huff { Huff { code: util.ints(size, 0), len: util.ints(size, 0), bitCount: util.ints(17, 0) } }

fn fixedLiteralEncoding() : Huff {
    var h = newHuff(MAX_NUM_LIT);
    var ch = 0;
    while ch < MAX_NUM_LIT {
        var bits = 0;
        var size = 0;
        if ch < 144 {
            bits = ch + 48;
            size = 8;
        } else if ch < 256 {
            bits = ch + 400 - 144;
            size = 9;
        } else if ch < 280 {
            bits = ch - 256;
            size = 7;
        } else {
            bits = ch + 192 - 280;
            size = 8;
        }
        h.code[ch] = reverseBits(bits, size);
        h.len[ch] = size;
        ch += 1;
    }
    h
}

fn fixedOffsetEncoding() : Huff {
    var h = newHuff(30);
    var ch = 0;
    while ch < 30 {
        h.code[ch] = reverseBits(ch, 5);
        h.len[ch] = 5;
        ch += 1;
    }
    h
}

fn bitLength(view Huff h, view List<int> freq) : int {
    var total = 0;
    var i = 0;
    while i < freq.len() {
        if freq[i] != 0 { total += freq[i] * h.len[i]; }
        i += 1;
    }
    total
}

// sortNodes sorts (literal, freq) nodes in lit/fr[lo:hi] by freq then
// literal (byFreq) or by literal (byLiteral); keys are distinct.
fn sortNodes(ref List<int> lit, ref List<int> fr, int lo, int hi, bool byFreq) {
    var i = lo + 1;
    while i < hi {
        let l = lit[i];
        let f = fr[i];
        var j = i;
        while j > lo {
            var less = false;
            if byFreq {
                if f == fr[j - 1] { less = l < lit[j - 1]; } else { less = f < fr[j - 1]; }
            } else {
                less = l < lit[j - 1];
            }
            if !less { break; }
            lit[j] = lit[j - 1];
            fr[j] = fr[j - 1];
            j -= 1;
        }
        lit[j] = l;
        fr[j] = f;
        i += 1;
    }
}

// bitCounts computes the number of codes of each length (the
// package-merge-like algorithm of Go's huffman_code.go). lit/fr hold n
// nodes sorted by freq and room for one more.
fn bitCounts(ref Huff h, ref List<int> lit, ref List<int> fr, int n, int maxBits0) : List<int> {
    var maxBits = maxBits0;
    lit[n] = 65535;
    fr[n] = MAX_INT32;
    if maxBits > n - 1 { maxBits = n - 1; }
    // levels: level, lastFreq, nextCharFreq, nextPairFreq, needed
    var lvLevel = util.ints(16, 0);
    var lvLast = util.ints(16, 0);
    var lvChar = util.ints(16, 0);
    var lvPair = util.ints(16, 0);
    var lvNeeded = util.ints(16, 0);
    var leaf = util.ints(256, 0);
    var level = 1;
    while level <= maxBits {
        lvLevel[level] = level;
        lvLast[level] = fr[1];
        lvChar[level] = fr[2];
        lvPair[level] = fr[0] + fr[1];
        leaf[level * 16 + level] = 2;
        if level == 1 { lvPair[level] = MAX_INT32; }
        level += 1;
    }
    lvNeeded[maxBits] = 2 * n - 4;
    level = maxBits;
    while true {
        if lvPair[level] == MAX_INT32 && lvChar[level] == MAX_INT32 {
            lvNeeded[level] = 0;
            lvPair[level + 1] = MAX_INT32;
            level += 1;
            continue;
        }
        let prevFreq = lvLast[level];
        if lvChar[level] < lvPair[level] {
            let nn = leaf[level * 16 + level] + 1;
            lvLast[level] = lvChar[level];
            leaf[level * 16 + level] = nn;
            lvChar[level] = fr[nn];
        } else {
            lvLast[level] = lvPair[level];
            var k = 0;
            while k < level {
                leaf[level * 16 + k] = leaf[(level - 1) * 16 + k];
                k += 1;
            }
            lvNeeded[lvLevel[level] - 1] = 2;
        }
        lvNeeded[level] -= 1;
        if lvNeeded[level] == 0 {
            if lvLevel[level] == maxBits { break; }
            lvPair[lvLevel[level] + 1] = prevFreq + lvLast[level];
            level += 1;
        } else {
            while lvNeeded[level - 1] > 0 { level -= 1; }
        }
    }
    if leaf[maxBits * 16 + maxBits] != n { panic("leafCounts[maxBits][maxBits] != n"); }
    var bitCount = List<int>();
    var b = 0;
    while b <= maxBits {
        ref bitCount.push(0);
        b += 1;
    }
    var bits = 1;
    level = maxBits;
    while level > 0 {
        bitCount[bits] = leaf[maxBits * 16 + level] - leaf[maxBits * 16 + level - 1];
        bits += 1;
        level -= 1;
    }
    bitCount
}

fn assignEncodingAndSize(ref Huff h, view List<int> bitCount, ref List<int> lit, ref List<int> fr, int count) {
    var code = 0;
    var end = count;
    var n = 0;
    while n < bitCount.len() {
        let bits = bitCount[n];
        code = (code << 1) & 65535;
        if n == 0 || bits == 0 {
            n += 1;
            continue;
        }
        let lo = end - bits;
        sortNodes(ref lit, ref fr, lo, end, false);
        var k = lo;
        while k < end {
            h.code[lit[k]] = reverseBits(code, n);
            h.len[lit[k]] = n;
            code = (code + 1) & 65535;
            k += 1;
        }
        end = lo;
        n += 1;
    }
}

fn generate(ref Huff h, view List<int> freq, int maxBits) {
    var lit = util.ints(freq.len() + 1, 0);
    var fr = util.ints(freq.len() + 1, 0);
    var count = 0;
    var i = 0;
    while i < freq.len() {
        if freq[i] != 0 {
            lit[count] = i;
            fr[count] = freq[i];
            count += 1;
        } else {
            h.len[i] = 0;
        }
        i += 1;
    }
    if count <= 2 {
        i = 0;
        while i < count {
            h.code[lit[i]] = i;
            h.len[lit[i]] = 1;
            i += 1;
        }
        return;
    }
    sortNodes(ref lit, ref fr, 0, count, true);
    let bc = bitCounts(ref h, ref lit, ref fr, count, maxBits);
    assignEncodingAndSize(ref h, bc, ref lit, ref fr, count);
}

// BitWriter is Go's huffmanBitWriter writing to out.
struct BitWriter {
    List<u8> out;
    int bits;
    int nbits;
    List<u8> bytes;
    int nbytes;
    List<int> codegenFreq;
    List<int> literalFreq;
    List<int> offsetFreq;
    List<int> codegen;
    Huff literalEncoding;
    Huff offsetEncoding;
    Huff codegenEncoding;
    Huff fixedLit;
    Huff fixedOff;
}

fn newBitWriter() : BitWriter {
    BitWriter {
        out: List<u8>(), bits: 0, nbits: 0, bytes: zeroBytes(248), nbytes: 0,
        codegenFreq: util.ints(CODEGEN_CODE_COUNT, 0), literalFreq: util.ints(MAX_NUM_LIT, 0), offsetFreq: util.ints(OFFSET_CODE_COUNT, 0),
        codegen: util.ints(MAX_NUM_LIT + OFFSET_CODE_COUNT + 1, 0), literalEncoding: newHuff(MAX_NUM_LIT), offsetEncoding: newHuff(OFFSET_CODE_COUNT),
        codegenEncoding: newHuff(CODEGEN_CODE_COUNT), fixedLit: fixedLiteralEncoding(), fixedOff: fixedOffsetEncoding(),
    }
}

fn zeroBytes(int n) : List<u8> {
    var b = List<u8>.withCapacity(n);
    var i = 0;
    while i < n {
        ref b.push(u8(0));
        i += 1;
    }
    b
}

impl BitWriter {
    fn write(ref self, int n) {
        var i = 0;
        while i < n {
            ref self.out.push(self.bytes[i]);
            i += 1;
        }
    }

    fn flush(ref self) {
        var n = self.nbytes;
        while self.nbits != 0 {
            self.bytes[n] = u8(self.bits & 255);
            self.bits = eval.lshr(self.bits, 8);
            if self.nbits > 8 { self.nbits -= 8; } else { self.nbits = 0; }
            n += 1;
        }
        self.bits = 0;
        ref self.write(n);
        self.nbytes = 0;
    }

    fn writeBits(ref self, int b, int nb) {
        self.bits = self.bits | (b << self.nbits);
        self.nbits += nb;
        if self.nbits >= 48 { ref self.emit48(); }
    }

    fn emit48(ref self) {
        let bits = self.bits;
        self.bits = eval.lshr(self.bits, 48);
        self.nbits -= 48;
        var n = self.nbytes;
        var k = 0;
        while k < 6 {
            self.bytes[n + k] = u8((bits >> (8 * k)) & 255);
            k += 1;
        }
        n += 6;
        if n >= BUFFER_FLUSH_SIZE {
            ref self.write(n);
            n = 0;
        }
        self.nbytes = n;
    }

    fn writeBytes(ref self, view List<u8> bs, int lo, int hi) {
        var n = self.nbytes;
        if self.nbits & 7 != 0 { panic("flate: writeBytes with unfinished bits"); }
        while self.nbits != 0 {
            self.bytes[n] = u8(self.bits & 255);
            self.bits = eval.lshr(self.bits, 8);
            self.nbits -= 8;
            n += 1;
        }
        if n != 0 { ref self.write(n); }
        self.nbytes = 0;
        var i = lo;
        while i < hi {
            ref self.out.push(bs[i]);
            i += 1;
        }
    }

    fn writeCode(ref self, int code, int len) {
        self.bits = self.bits | (code << self.nbits);
        self.nbits += len;
        if self.nbits >= 48 { ref self.emit48(); }
    }

    fn generateCodegen(ref self, int numLiterals, int numOffsets, bool huffOff) {
        var i = 0;
        while i < CODEGEN_CODE_COUNT {
            self.codegenFreq[i] = 0;
            i += 1;
        }
        i = 0;
        while i < numLiterals {
            self.codegen[i] = self.literalEncoding.len[i];
            i += 1;
        }
        i = 0;
        while i < numOffsets {
            if huffOff { self.codegen[numLiterals + i] = if i == 0 { 1 } else { 0 }; } else { self.codegen[numLiterals + i] = self.offsetEncoding.len[i]; }
            i += 1;
        }
        self.codegen[numLiterals + numOffsets] = BAD_CODE;
        var size = self.codegen[0];
        var count = 1;
        var outIndex = 0;
        var inIndex = 1;
        while size != BAD_CODE {
            let nextSize = self.codegen[inIndex];
            inIndex += 1;
            if nextSize == size {
                count += 1;
                continue;
            }
            if size != 0 {
                self.codegen[outIndex] = size;
                outIndex += 1;
                self.codegenFreq[size] += 1;
                count -= 1;
                while count >= 3 {
                    var n = 6;
                    if n > count { n = count; }
                    self.codegen[outIndex] = 16;
                    outIndex += 1;
                    self.codegen[outIndex] = n - 3;
                    outIndex += 1;
                    self.codegenFreq[16] += 1;
                    count -= n;
                }
            } else {
                while count >= 11 {
                    var n = 138;
                    if n > count { n = count; }
                    self.codegen[outIndex] = 18;
                    outIndex += 1;
                    self.codegen[outIndex] = n - 11;
                    outIndex += 1;
                    self.codegenFreq[18] += 1;
                    count -= n;
                }
                if count >= 3 {
                    self.codegen[outIndex] = 17;
                    outIndex += 1;
                    self.codegen[outIndex] = count - 3;
                    outIndex += 1;
                    self.codegenFreq[17] += 1;
                    count = 0;
                }
            }
            count -= 1;
            while count >= 0 {
                self.codegen[outIndex] = size;
                outIndex += 1;
                self.codegenFreq[size] += 1;
                count -= 1;
            }
            size = nextSize;
            count = 1;
        }
        self.codegen[outIndex] = BAD_CODE;
    }

    // dynamicSize returns the size of a dynamic block; numCodegens is left
    // in the second element.
    fn dynamicSize(view self, int litOffBits, int extraBits) : List<int> {
        var numCodegens = CODEGEN_CODE_COUNT;
        while numCodegens > 4 && self.codegenFreq[codegenOrder(numCodegens - 1)] == 0 { numCodegens -= 1; }
        let header = 3 + 5 + 5 + 4 + 3 * numCodegens + bitLength(self.codegenEncoding, self.codegenFreq) + self.codegenFreq[16] * 2 + self.codegenFreq[17] * 3 + self.codegenFreq[18] * 7;
        var r = List<int>();
        ref r.push(header + litOffBits + extraBits);
        ref r.push(numCodegens);
        r
    }

    fn writeDynamicHeader(ref self, int numLiterals, int numOffsets, int numCodegens, bool isEof) {
        var firstBits = 4;
        if isEof { firstBits = 5; }
        ref self.writeBits(firstBits, 3);
        ref self.writeBits(numLiterals - 257, 5);
        ref self.writeBits(numOffsets - 1, 5);
        ref self.writeBits(numCodegens - 4, 4);
        var i = 0;
        while i < numCodegens {
            ref self.writeBits(self.codegenEncoding.len[codegenOrder(i)], 3);
            i += 1;
        }
        i = 0;
        while true {
            let codeWord = self.codegen[i];
            i += 1;
            if codeWord == BAD_CODE { break; }
            ref self.writeCode(self.codegenEncoding.code[codeWord], self.codegenEncoding.len[codeWord]);
            if codeWord == 16 {
                ref self.writeBits(self.codegen[i], 2);
                i += 1;
            } else if codeWord == 17 {
                ref self.writeBits(self.codegen[i], 3);
                i += 1;
            } else if codeWord == 18 {
                ref self.writeBits(self.codegen[i], 7);
                i += 1;
            }
        }
    }

    fn writeStoredHeader(ref self, int length, bool isEof) {
        var flag = 0;
        if isEof { flag = 1; }
        ref self.writeBits(flag, 3);
        ref self.flush();
        ref self.writeBits(length, 16);
        ref self.writeBits((~length) & 65535, 16);
    }

    fn writeFixedHeader(ref self, bool isEof) {
        var value = 2;
        if isEof { value = 3; }
        ref self.writeBits(value, 3);
    }

    // writeBlock writes tokens; the input window is in[lo:hi] when
    // hasInput (Go's non-nil input).
    fn writeBlock(ref self, view List<int> tokens0, bool eof, view List<u8> input, int lo, int hi, bool hasInput) {
        var tokens = tokens0;
        ref tokens.push(END_BLOCK_MARKER);
        let nn = ref self.indexTokens(tokens);
        let numLiterals = nn[0];
        let numOffsets = nn[1];
        var extraBits = 0;
        let storable = hasInput && hi - lo <= MAX_STORE_BLOCK_SIZE;
        let storedSize = (hi - lo + 5) * 8;
        if storable {
            var lengthCode = LENGTH_CODES_START + 8;
            while lengthCode < numLiterals {
                extraBits += self.literalFreq[lengthCode] * lengthExtraBits(lengthCode - LENGTH_CODES_START);
                lengthCode += 1;
            }
            var offsetCode = 4;
            while offsetCode < numOffsets {
                extraBits += self.offsetFreq[offsetCode] * offsetExtraBits(offsetCode);
                offsetCode += 1;
            }
        }
        var fixed = true;
        var size = 3 + bitLength(self.fixedLit, self.literalFreq) + bitLength(self.fixedOff, self.offsetFreq) + extraBits;
        ref self.generateCodegen(numLiterals, numOffsets, false);
        generate(ref self.codegenEncoding, self.codegenFreq, 7);
        let ds = self.dynamicSize(bitLength(self.literalEncoding, self.literalFreq) + bitLength(self.offsetEncoding, self.offsetFreq), extraBits);
        let dynamicSize = ds[0];
        let numCodegens = ds[1];
        if dynamicSize < size {
            size = dynamicSize;
            fixed = false;
        }
        if storable && storedSize < size {
            ref self.writeStoredHeader(hi - lo, eof);
            ref self.writeBytes(input, lo, hi);
            return;
        }
        if fixed { ref self.writeFixedHeader(eof); } else { ref self.writeDynamicHeader(numLiterals, numOffsets, numCodegens, eof); }
        ref self.writeTokens(tokens, fixed);
    }

    fn indexTokens(ref self, view List<int> tokens) : List<int> {
        var i = 0;
        while i < MAX_NUM_LIT {
            self.literalFreq[i] = 0;
            i += 1;
        }
        i = 0;
        while i < OFFSET_CODE_COUNT {
            self.offsetFreq[i] = 0;
            i += 1;
        }
        for t in tokens {
            if t < MATCH_TYPE {
                self.literalFreq[t] += 1;
                continue;
            }
            let length = (t - MATCH_TYPE) >> LENGTH_SHIFT;
            let offset = t & OFFSET_MASK;
            self.literalFreq[LENGTH_CODES_START + lengthCode(length)] += 1;
            self.offsetFreq[offsetCode(offset)] += 1;
        }
        var numLiterals = MAX_NUM_LIT;
        while self.literalFreq[numLiterals - 1] == 0 { numLiterals -= 1; }
        var numOffsets = OFFSET_CODE_COUNT;
        while numOffsets > 0 && self.offsetFreq[numOffsets - 1] == 0 { numOffsets -= 1; }
        if numOffsets == 0 {
            self.offsetFreq[0] = 1;
            numOffsets = 1;
        }
        generate(ref self.literalEncoding, self.literalFreq, 15);
        generate(ref self.offsetEncoding, self.offsetFreq, 15);
        var r = List<int>();
        ref r.push(numLiterals);
        ref r.push(numOffsets);
        r
    }

    fn writeTokens(ref self, view List<int> tokens, bool fixed) {
        for t in tokens {
            if t < MATCH_TYPE {
                if fixed { ref self.writeCode(self.fixedLit.code[t], self.fixedLit.len[t]); } else { ref self.writeCode(self.literalEncoding.code[t], self.literalEncoding.len[t]); }
                continue;
            }
            let length = (t - MATCH_TYPE) >> LENGTH_SHIFT;
            let lc = lengthCode(length);
            let ls = lc + LENGTH_CODES_START;
            if fixed { ref self.writeCode(self.fixedLit.code[ls], self.fixedLit.len[ls]); } else { ref self.writeCode(self.literalEncoding.code[ls], self.literalEncoding.len[ls]); }
            let elb = lengthExtraBits(lc);
            if elb > 0 { ref self.writeBits(length - lengthBase(lc), elb); }
            let offset = t & OFFSET_MASK;
            let oc = offsetCode(offset);
            if fixed { ref self.writeCode(self.fixedOff.code[oc], self.fixedOff.len[oc]); } else { ref self.writeCode(self.offsetEncoding.code[oc], self.offsetEncoding.len[oc]); }
            let eob = offsetExtraBits(oc);
            if eob > 0 { ref self.writeBits(offset - offsetBase(oc), eob); }
        }
    }
}

// Compressor is Go's compressor at levels 2..9.
struct Compressor {
    int level;
    int good;
    int lazy;
    int nice;
    int chain;
    int fastSkipHashing;
    BitWriter w;
    int chainHead;
    List<int> hashHead;
    List<int> hashPrev;
    int hashOffset;
    int index;
    List<u8> window;
    int windowEnd;
    int blockStart;
    bool byteAvailable;
    bool sync;
    List<int> tokens;
    int length;
    int offset;
    int maxInsertIndex;
}

fn newCompressor(int level) : Compressor {
    if level < 2 || level > 9 { panic("flate: level {level} not ported"); }
    let good = [0, 0, 4, 4, 4, 8, 8, 8, 32, 32];
    let lazy = [0, 0, 0, 0, 4, 16, 16, 32, 128, 258];
    let nice = [0, 0, 16, 32, 16, 32, 128, 128, 258, 258];
    let chain = [0, 0, 8, 32, 16, 32, 128, 256, 1024, 4096];
    var fsh = SKIP_NEVER;
    if level == 2 { fsh = 5; }
    if level == 3 { fsh = 6; }
    Compressor {
        level: level, good: good[level], lazy: lazy[level], nice: nice[level], chain: chain[level], fastSkipHashing: fsh,
        w: newBitWriter(), chainHead: -1, hashHead: util.ints(HASH_SIZE, 0), hashPrev: util.ints(WINDOW_SIZE, 0), hashOffset: 1,
        index: 0, window: zeroBytes(2 * WINDOW_SIZE), windowEnd: 0, blockStart: 0, byteAvailable: false, sync: false,
        tokens: List<int>(), length: MIN_MATCH_LENGTH - 1, offset: 0, maxInsertIndex: 0,
    }
}

fn hash4(view List<u8> b, int i) : int {
    let x = int(b[i + 3]) | (int(b[i + 2]) << 8) | (int(b[i + 1]) << 16) | (int(b[i]) << 24);
    ((x * 506832829) & 4294967295) >> (32 - HASH_BITS)
}

impl Compressor {
    fn fillDeflate(ref self, view List<u8> b, int from) : int {
        if self.index >= 2 * WINDOW_SIZE - (MIN_MATCH_LENGTH + MAX_MATCH_LENGTH) {
            var i = 0;
            while i < WINDOW_SIZE {
                self.window[i] = self.window[WINDOW_SIZE + i];
                i += 1;
            }
            self.index -= WINDOW_SIZE;
            self.windowEnd -= WINDOW_SIZE;
            if self.blockStart >= WINDOW_SIZE { self.blockStart -= WINDOW_SIZE; } else { self.blockStart = MAX_INT32; }
            self.hashOffset += WINDOW_SIZE;
            if self.hashOffset > MAX_HASH_OFFSET {
                let delta = self.hashOffset - 1;
                self.hashOffset -= delta;
                self.chainHead -= delta;
                i = 0;
                while i < WINDOW_SIZE {
                    let v = self.hashPrev[i];
                    if v > delta { self.hashPrev[i] = v - delta; } else { self.hashPrev[i] = 0; }
                    i += 1;
                }
                i = 0;
                while i < HASH_SIZE {
                    let v = self.hashHead[i];
                    if v > delta { self.hashHead[i] = v - delta; } else { self.hashHead[i] = 0; }
                    i += 1;
                }
            }
        }
        var n = b.len() - from;
        if n > 2 * WINDOW_SIZE - self.windowEnd { n = 2 * WINDOW_SIZE - self.windowEnd; }
        var i = 0;
        while i < n {
            self.window[self.windowEnd + i] = b[from + i];
            i += 1;
        }
        self.windowEnd += n;
        n
    }

    fn writeBlockAt(ref self, int index) {
        if index > 0 {
            let has = self.blockStart <= index;
            var lo = 0;
            var hi = 0;
            if has {
                lo = self.blockStart;
                hi = index;
            }
            self.blockStart = index;
            let toks = self.tokens;
            ref self.w.writeBlock(toks, false, self.window, lo, hi, has);
        }
    }

    fn findMatch(view self, int pos, int prevHead, int prevLength, int lookahead) : List<int> {
        var minMatchLook = MAX_MATCH_LENGTH;
        if lookahead < minMatchLook { minMatchLook = lookahead; }
        let winLen = pos + minMatchLook;
        var nice = winLen - pos;
        if self.nice < nice { nice = self.nice; }
        var tries = self.chain;
        var length = prevLength;
        if length >= self.good { tries = tries >> 2; }
        var wEnd = self.window[pos + length];
        let minIndex = pos - WINDOW_SIZE;
        var offset = 0;
        var ok = false;
        var i = prevHead;
        while tries > 0 {
            if wEnd == self.window[i + length] {
                // matchLen(win[i:], wPos, minMatchLook)
                var n = 0;
                while n < minMatchLook && self.window[i + n] == self.window[pos + n] { n += 1; }
                if n > length && (n > MIN_MATCH_LENGTH || pos - i <= 4096) {
                    length = n;
                    offset = pos - i;
                    ok = true;
                    if n >= nice { break; }
                    wEnd = self.window[pos + n];
                }
            }
            if i == minIndex { break; }
            i = self.hashPrev[i & WINDOW_MASK] - self.hashOffset;
            if i < minIndex || i < 0 { break; }
            tries -= 1;
        }
        var r = List<int>();
        ref r.push(length);
        ref r.push(offset);
        ref r.push(if ok { 1 } else { 0 });
        r
    }

    fn deflate(ref self) {
        if self.windowEnd - self.index < MIN_MATCH_LENGTH + MAX_MATCH_LENGTH && !self.sync { return; }
        self.maxInsertIndex = self.windowEnd - (MIN_MATCH_LENGTH - 1);
        while true {
            let lookahead = self.windowEnd - self.index;
            if lookahead < MIN_MATCH_LENGTH + MAX_MATCH_LENGTH {
                if !self.sync { break; }
                if lookahead == 0 {
                    if self.byteAvailable {
                        ref self.tokens.push(int(self.window[self.index - 1]));
                        self.byteAvailable = false;
                    }
                    if self.tokens.len() > 0 {
                        ref self.writeBlockAt(self.index);
                        ref self.tokens.clear();
                    }
                    break;
                }
            }
            if self.index < self.maxInsertIndex {
                let h = hash4(self.window, self.index);
                self.chainHead = self.hashHead[h & HASH_MASK];
                self.hashPrev[self.index & WINDOW_MASK] = self.chainHead;
                self.hashHead[h & HASH_MASK] = self.index + self.hashOffset;
            }
            let prevLength = self.length;
            let prevOffset = self.offset;
            self.length = MIN_MATCH_LENGTH - 1;
            self.offset = 0;
            var minIndex = self.index - WINDOW_SIZE;
            if minIndex < 0 { minIndex = 0; }
            let skipNever = self.fastSkipHashing == SKIP_NEVER;
            if self.chainHead - self.hashOffset >= minIndex && ((!skipNever && lookahead > MIN_MATCH_LENGTH - 1) || (skipNever && lookahead > prevLength && prevLength < self.lazy)) {
                let m = self.findMatch(self.index, self.chainHead - self.hashOffset, MIN_MATCH_LENGTH - 1, lookahead);
                if m[2] == 1 {
                    self.length = m[0];
                    self.offset = m[1];
                }
            }
            if (!skipNever && self.length >= MIN_MATCH_LENGTH) || (skipNever && prevLength >= MIN_MATCH_LENGTH && self.length <= prevLength) {
                if !skipNever {
                    ref self.tokens.push(MATCH_TYPE + ((self.length - BASE_MATCH_LENGTH) << LENGTH_SHIFT) + self.offset - BASE_MATCH_OFFSET);
                } else {
                    ref self.tokens.push(MATCH_TYPE + ((prevLength - BASE_MATCH_LENGTH) << LENGTH_SHIFT) + prevOffset - BASE_MATCH_OFFSET);
                }
                if self.length <= self.fastSkipHashing {
                    var newIndex = 0;
                    if !skipNever { newIndex = self.index + self.length; } else { newIndex = self.index + prevLength - 1; }
                    var index = self.index + 1;
                    while index < newIndex {
                        if index < self.maxInsertIndex {
                            let h = hash4(self.window, index);
                            self.hashPrev[index & WINDOW_MASK] = self.hashHead[h & HASH_MASK];
                            self.hashHead[h & HASH_MASK] = index + self.hashOffset;
                        }
                        index += 1;
                    }
                    self.index = index;
                    if skipNever {
                        self.byteAvailable = false;
                        self.length = MIN_MATCH_LENGTH - 1;
                    }
                } else {
                    self.index += self.length;
                }
                if self.tokens.len() == MAX_FLATE_BLOCK_TOKENS {
                    ref self.writeBlockAt(self.index);
                    ref self.tokens.clear();
                }
            } else {
                if !skipNever || self.byteAvailable {
                    var i = self.index - 1;
                    if !skipNever { i = self.index; }
                    ref self.tokens.push(int(self.window[i]));
                    if self.tokens.len() == MAX_FLATE_BLOCK_TOKENS {
                        ref self.writeBlockAt(i + 1);
                        ref self.tokens.clear();
                    }
                }
                self.index += 1;
                if skipNever { self.byteAvailable = true; }
            }
        }
    }

    fn write(ref self, view List<u8> b) {
        var from = 0;
        while from < b.len() {
            ref self.deflate();
            from += ref self.fillDeflate(b, from);
        }
    }

    fn close(ref self) {
        self.sync = true;
        ref self.deflate();
        ref self.w.writeStoredHeader(0, true);
        ref self.w.flush();
    }
}

// Zlib is a zlib stream at a level (Go's zlib.Writer without a
// dictionary): write the data in the caller's pieces, then close.
struct Zlib {
    Compressor c;
    int a;
    int b;
}

fn newZlib(int level) : Zlib {
    var z = Zlib { c: newCompressor(level), a: 1, b: 0 };
    var h1 = 0;
    if level >= 7 { h1 = 3 << 6; } else if level == 6 { h1 = 2 << 6; } else if level >= 2 { h1 = 1 << 6; }
    h1 += 31 - ((120 * 256 + h1) % 31);
    ref z.c.w.out.push(u8(120));
    ref z.c.w.out.push(u8(h1));
    z
}

impl Zlib {
    fn write(ref self, view List<u8> p) {
        if p.len() == 0 { return; }
        ref self.c.write(p);
        for x in p {
            self.a = (self.a + int(x)) % 65521;
            self.b = (self.b + self.a) % 65521;
        }
    }

    // close finishes the stream and returns its bytes.
    fn close(ref self) : List<u8> {
        ref self.c.close();
        let sum = (self.b << 16) | self.a;
        ref self.c.w.out.push(u8((sum >> 24) & 255));
        ref self.c.w.out.push(u8((sum >> 16) & 255));
        ref self.c.w.out.push(u8((sum >> 8) & 255));
        ref self.c.w.out.push(u8(sum & 255));
        self.c.w.out
    }
}
