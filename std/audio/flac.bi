// FLAC decoding (RFC 9639): the STREAMINFO block, then frames of
// constant, verbatim, fixed and LPC subframes with Rice-coded residuals,
// stereo decorrelation and wasted bits, at 4 to 32 bits per sample and 1
// to 8 channels. Frames whose CRC-16 fails are skipped. The output is
// exact: an n-bit sample s is s / 2^(n-1), which a 32-bit float holds
// exactly up to 24 bits.

// FlacBits reads big-endian bits from a buffer with at least 8 zero bytes
// past its end; reads past the end clamp to it, so damaged data reads
// zeros and the caller checks over() at a safe point.
struct FlacBits {
    *u8 p;
    int pos;     // in bits
    int len;     // in bytes
}

impl FlacBits {
    fn word(view self) : u64 unsafe {
        var at = self.pos >> 3;
        if at > self.len { at = self.len; }
        let w = core.bswap(mem.cast<u64>(mem.offset(self.p, at))[0]);
        w << u64(self.pos & 7)
    }

    // read reads k bits (0 to 56) as an unsigned number.
    fn read(ref self, int k) : int unsafe {
        if k == 0 { return 0; }
        let w = self.word();
        self.pos += k;
        int(w >> u64(64 - k))
    }

    // signed reads k bits (0 to 64) as a two's complement number.
    fn signed(ref self, int k) : int unsafe {
        if k == 0 { return 0; }
        if k > 56 {
            let hi = ref self.signed(k - 32);
            return (hi << 32) | ref self.read(32);
        }
        let v = ref self.read(k);
        (v << (64 - k)) >> (64 - k)
    }

    // unary counts zero bits up to the next one bit and skips that too.
    fn unary(ref self) : int unsafe {
        var n = 0;
        loop {
            // the word's top 56 bits are all real bits from pos on
            let top = self.word() & 18446744073709551360;   // ~0xFF
            if top != 0 {
                let z = core.clz(top);
                self.pos += z + 1;
                return n + z;
            }
            n += 56;
            self.pos += 56;
            if (self.pos >> 3) > self.len { return n; }
        }
    }

    fn align(ref self) { self.pos = (self.pos + 7) & ~7; }
    fn over(view self) : bool { self.pos > self.len * 8 }
}

struct FlacDecoder : Decoder {
    List<u8> data;       // the file, and 8 zero bytes
    int len;             // the file's length
    int first;           // where the first frame starts
    int pos;             // where the next frame starts
    int srcCh;           // the stream's channels
    int bps;             // its bits per sample
    int maxBlock;
    List<int> work;      // a frame's samples, channel after channel
    List<int> lpc;       // a subframe's coefficients
    List<u8> crc8;
    List<u16> crc16;
}

impl FlacDecoder {
    fn next(ref self, ref List<f32> out) : bool ! AudioError {
        while self.pos < self.len {
            match ref self.frame(ref out) {
                Ok(n) => {
                    if n > 0 { return true; }
                },
                Err(e) => { return e; },
            }
        }
        false
    }

    fn restart(ref self) : void ! AudioError { self.pos = self.first; }
    fn kind(view self) : str { "flac" }

    // frame decodes the frame at or after pos and returns its frame
    // count, 0 for a damaged frame it skipped, moving pos past it.
    priv fn frame(ref self, ref List<f32> out) : int ! AudioError unsafe {
        let p = mem.cast<u8>(self.data.asSlice().data());
        // find the sync code with a header whose CRC-8 holds
        var at = self.pos;
        var hdr = -1;
        while at + 1 < self.len {
            if p[at] == 255 && (p[at + 1] & 254) == 248 {
                hdr = self.header(p, at);
                if hdr > 0 { break; }
            }
            at += 1;
        }
        if hdr <= 0 {
            self.pos = self.len;
            return 0;
        }
        var b = FlacBits { p: p, pos: (at + 2) * 8, len: self.len };
        let bsCode = ref b.read(4);
        let srCode = ref b.read(4);
        let chCode = ref b.read(4);
        let ssCode = ref b.read(3);
        ref b.read(1);
        skipUtf8(ref b);
        var block = 0;
        if bsCode == 1 { block = 192; }
        else if bsCode >= 2 && bsCode <= 5 { block = 576 << (bsCode - 2); }
        else if bsCode == 6 { block = ref b.read(8) + 1; }
        else if bsCode == 7 { block = ref b.read(16) + 1; }
        else { block = 256 << (bsCode - 8); }
        if srCode == 12 { ref b.read(8); }
        else if srCode == 13 || srCode == 14 { ref b.read(16); }
        ref b.read(8);    // the CRC-8 header checked
        let bps = match ssCode {
            1 => 8,
            2 => 12,
            4 => 16,
            5 => 20,
            6 => 24,
            7 => 32,
            _ => self.bps,
        };
        let nch = chCode < 8 ? chCode + 1 : 2;
        if nch != self.srcCh {
            return AudioError.BadData("FLAC: a frame of {nch} channels in a stream of {self.srcCh}");
        }
        let need = nch * block;
        while self.work.len() < need { ref self.work.push(0); }
        let w = mem.cast<int>(self.work.asSlice().data());
        for c in 0..nch {
            // the side channel has a bit more
            var cb = bps;
            if (chCode == 8 && c == 1) || (chCode == 9 && c == 0) || (chCode == 10 && c == 1) { cb += 1; }
            if !(ref self.subframe(ref b, mem.offset(w, c * block), block, cb)?) {
                self.pos = at + 2;
                return 0;
            }
            if b.over() {
                // cut short: the file ends here
                self.pos = self.len;
                return 0;
            }
        }
        ref b.align();
        let end = b.pos >> 3;
        if end + 2 > self.len {
            self.pos = self.len;
            return 0;
        }
        let want = (int(p[end]) << 8) | int(p[end + 1]);
        if crc16(self.crc16, p, at, end) != want {
            // damaged: look for the next frame after this sync code
            self.pos = at + 2;
            return 0;
        }
        self.pos = end + 2;
        decorrelate(w, block, chCode);
        // to float, the first two channels interleaved
        let oc = nch > 2 ? 2 : nch;
        let scale = 1.0 / f64(1 << (bps - 1));
        let f = f32(scale);
        ref out.reserve(block * oc);
        if oc == 1 {
            for i in 0..block { ref out.push(f32(w[i]) * f); }
        } else {
            let r = mem.offset(w, block);
            for i in 0..block {
                ref out.push(f32(w[i]) * f);
                ref out.push(f32(r[i]) * f);
            }
        }
        block
    }

    // header checks the frame header at at: its fields and CRC-8. It
    // returns its length in bytes, or 0 when it is not a header.
    priv fn header(view self, *u8 p, int at) : int unsafe {
        if at + 16 > self.len + 8 { return 0; }
        let b2 = int(p[at + 2]);
        let b3 = int(p[at + 3]);
        let bsCode = b2 >> 4;
        let srCode = b2 & 15;
        let chCode = b3 >> 4;
        let ssCode = (b3 >> 1) & 7;
        if bsCode == 0 || srCode == 15 || chCode > 10 || ssCode == 3 || (b3 & 1) != 0 { return 0; }
        var n = 4;
        // the frame or sample number, UTF-8 style
        let u = int(p[at + 4]);
        var extra = 0;
        if u < 128 { extra = 0; }
        else if u >= 192 && u < 224 { extra = 1; }
        else if u >= 224 && u < 240 { extra = 2; }
        else if u >= 240 && u < 248 { extra = 3; }
        else if u >= 248 && u < 252 { extra = 4; }
        else if u >= 252 && u < 254 { extra = 5; }
        else if u == 254 { extra = 6; }
        else { return 0; }
        n += 1 + extra;
        if bsCode == 6 { n += 1; }
        if bsCode == 7 { n += 2; }
        if srCode == 12 { n += 1; }
        if srCode == 13 || srCode == 14 { n += 2; }
        if at + n >= self.len { return 0; }
        var c = 0;
        for i in 0..n { c = int(self.crc8[c ^ int(p[at + i])]); }
        if c != int(p[at + n]) { return 0; }
        n + 1
    }

    // subframe decodes one channel's block samples into out; false for a
    // subframe this decoder cannot read (a reserved type).
    priv fn subframe(ref self, ref FlacBits b, *int out, int block, int bps) : bool ! AudioError unsafe {
        if ref b.read(1) != 0 { return false; }
        let kind = ref b.read(6);
        var wasted = 0;
        if ref b.read(1) == 1 { wasted = ref b.unary() + 1; }
        let sb = bps - wasted;
        if sb < 1 { return false; }
        if kind == 0 {
            let v = ref b.signed(sb);
            for i in 0..block { out[i] = v; }
        } else if kind == 1 {
            for i in 0..block { out[i] = ref b.signed(sb); }
        } else if kind >= 8 && kind <= 12 {
            let order = kind - 8;
            if order > block { return false; }
            for i in 0..order { out[i] = ref b.signed(sb); }
            if !residual(ref b, out, block, order) { return false; }
            fixedPredict(out, block, order);
        } else if kind >= 32 {
            let order = kind - 31;
            if order > block { return false; }
            for i in 0..order { out[i] = ref b.signed(sb); }
            let prec = ref b.read(4) + 1;
            if prec == 16 { return false; }
            let shift = ref b.signed(5);
            if shift < 0 { return false; }
            ref self.lpc.clear();
            for i in 0..order { ref self.lpc.push(ref b.signed(prec)); }
            if !residual(ref b, out, block, order) { return false; }
            lpcPredict(out, block, mem.cast<int>(self.lpc.asSlice().data()), order, shift);
        } else {
            return false;
        }
        if wasted > 0 {
            for i in 0..block { out[i] = out[i] << wasted; }
        }
        true
    }
}

// flacOpen reads a FLAC file's metadata, which starts at skip.
fn flacOpen(view List<u8> bytes, int skip) : Shared<FlacDecoder> ! AudioError {
    var at = skip + 4;
    var rate = 0;
    var ch = 0;
    var bps = 0;
    var total = -1;
    var maxBlock = 0;
    var last = false;
    while !last {
        if at + 4 > bytes.len() { return AudioError.BadData("FLAC: the metadata runs past the end of the file"); }
        last = (bytes[at] & 128) != 0;
        let kind = int(bytes[at] & 127);
        let size = (int(bytes[at + 1]) << 16) | (int(bytes[at + 2]) << 8) | int(bytes[at + 3]);
        let body = at + 4;
        if body + size > bytes.len() { return AudioError.BadData("FLAC: the metadata runs past the end of the file"); }
        if kind == 0 {
            if size < 34 { return AudioError.BadData("FLAC: short STREAMINFO"); }
            maxBlock = (int(bytes[body + 2]) << 8) | int(bytes[body + 3]);
            let b10 = int(bytes[body + 10]);
            let b11 = int(bytes[body + 11]);
            let b12 = int(bytes[body + 12]);
            let b13 = int(bytes[body + 13]);
            rate = (b10 << 12) | (b11 << 4) | (b12 >> 4);
            ch = ((b12 >> 1) & 7) + 1;
            bps = (((b12 & 1) << 4) | (b13 >> 4)) + 1;
            total = ((b13 & 15) << 32) | (int(bytes[body + 14]) << 24) | (int(bytes[body + 15]) << 16) | (int(bytes[body + 16]) << 8) | int(bytes[body + 17]);
            if total == 0 { total = -1; }
        } else if at == skip + 4 {
            return AudioError.BadData("FLAC: no STREAMINFO");
        }
        at = body + size;
    }
    if rate <= 0 || ch == 0 { return AudioError.BadData("FLAC: no STREAMINFO"); }
    var data = List<u8>.withCapacity(bytes.len() + 8);
    for x in bytes { ref data.push(x); }
    for i in 0..8 { ref data.push(0); }
    new FlacDecoder {
        ch: ch > 2 ? 2 : ch,
        hz: rate,
        total: total,
        data: data,
        len: bytes.len(),
        first: at,
        pos: at,
        srcCh: ch,
        bps: bps,
        maxBlock: maxBlock,
        work: List<int>(),
        lpc: List<int>(),
        crc8: crc8Table(),
        crc16: crc16Table(),
    }
}

// decodeFlac decodes a FLAC file's bytes.
fn decodeFlac(view List<u8> bytes) : Sound ! AudioError {
    var d = flacOpen(bytes, id3Size(bytes))?;
    ref d.readAll()
}

fn skipUtf8(ref FlacBits b) unsafe {
    let u = ref b.read(8);
    var extra = 0;
    if u >= 192 && u < 224 { extra = 1; }
    else if u >= 224 && u < 240 { extra = 2; }
    else if u >= 240 && u < 248 { extra = 3; }
    else if u >= 248 && u < 252 { extra = 4; }
    else if u >= 252 && u < 254 { extra = 5; }
    else if u == 254 { extra = 6; }
    ref b.read(8 * extra);
}

// residual reads the Rice-coded residual of a subframe into out[order..block).
fn residual(ref FlacBits b, *int out, int block, int order) : bool unsafe {
    let method = ref b.read(2);
    if method > 1 { return false; }
    let pbits = method == 0 ? 4 : 5;
    let escape = method == 0 ? 15 : 31;
    let porder = ref b.read(4);
    let parts = 1 << porder;
    let each = block >> porder;
    if (each << porder) != block || each < order { return false; }
    var i = order;
    for part in 0..parts {
        let end = (part + 1) * each;
        let k = ref b.read(pbits);
        if k == escape {
            let raw = ref b.read(5);
            while i < end {
                out[i] = ref b.signed(raw);
                i += 1;
            }
        } else {
            while i < end {
                let q = ref b.unary();
                let v = (q << k) | ref b.read(k);
                out[i] = (v >> 1) ^ -(v & 1);
                i += 1;
            }
            if b.over() { return false; }
        }
    }
    true
}

fn fixedPredict(*int s, int n, int order) unsafe {
    match order {
        1 => { for i in 1..n { s[i] += s[i - 1]; } },
        2 => { for i in 2..n { s[i] += 2 * s[i - 1] - s[i - 2]; } },
        3 => { for i in 3..n { s[i] += 3 * s[i - 1] - 3 * s[i - 2] + s[i - 3]; } },
        4 => { for i in 4..n { s[i] += 4 * s[i - 1] - 6 * s[i - 2] + 4 * s[i - 3] - s[i - 4]; } },
        _ => {},
    }
}

fn lpcPredict(*int s, int n, *int c, int order, int shift) unsafe {
    for i in order..n {
        var sum = 0;
        for j in 0..order { sum += c[j] * s[i - 1 - j]; }
        s[i] += sum >> shift;
    }
}

// decorrelate turns left/side, side/right and mid/side pairs into left
// and right.
fn decorrelate(*int w, int block, int chCode) unsafe {
    let l = w;
    let r = mem.offset(w, block);
    if chCode == 8 {
        for i in 0..block { r[i] = l[i] - r[i]; }
    } else if chCode == 9 {
        for i in 0..block { l[i] = l[i] + r[i]; }
    } else if chCode == 10 {
        for i in 0..block {
            let side = r[i];
            let mid = (l[i] << 1) | (side & 1);
            l[i] = (mid + side) >> 1;
            r[i] = (mid - side) >> 1;
        }
    }
}

fn crc8Table() : List<u8> {
    var t = List<u8>.withCapacity(256);
    for i in 0..256 {
        var c = i;
        for k in 0..8 { c = (c & 128) != 0 ? ((c << 1) ^ 7) & 255 : (c << 1) & 255; }
        ref t.push(u8(c));
    }
    t
}

fn crc16Table() : List<u16> {
    var t = List<u16>.withCapacity(256);
    for i in 0..256 {
        var c = i << 8;
        for k in 0..8 { c = (c & 32768) != 0 ? ((c << 1) ^ 32773) & 65535 : (c << 1) & 65535; }
        ref t.push(u16(c));
    }
    t
}

fn crc16(view List<u16> t, *u8 p, int from, int to) : int unsafe {
    let tp = mem.cast<u16>(t.asSlice().data());
    var c = 0;
    for i in from..to { c = ((c << 8) & 65535) ^ int(tp[(c >> 8) ^ int(p[i])]); }
    c
}
