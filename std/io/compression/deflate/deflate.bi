// deflate: the deflate format (RFC 1951) and its zlib (RFC 1950) and gzip
// (RFC 1952) framings, with CRC-32 and Adler-32.
//
//   let packed = deflate.compress(data);                 // raw deflate, level 6
//   let back = deflate.decompress(packed)?;
//   let gz = deflate.compress(data, 9, deflate.Format.Gzip);
//
// std.io.compression.zlib and std.io.compression.gzip wrap the framed forms.
// Inflater and Deflater work on a stream a chunk at a time.

// Format is the framing around the deflate data.
enum Format {
    Raw,     // bare deflate blocks
    Zlib,    // 2-byte header, Adler-32 trailer
    Gzip,    // gzip member header, CRC-32 and size trailer; members may follow each other
}

const NO_COMPRESSION = 0;
const BEST_SPEED = 1;
const DEFAULT_LEVEL = 6;
const BEST_COMPRESSION = 9;

// compress compresses data at level 0 (stored) to 9 (smallest); levels
// outside 0..9 are clamped.
fn compress(view List<u8> data, int level = 6, Format format = Format.Raw) : List<u8> unsafe {
    let src = data.asSlice().data();
    let n = data.len;
    var out = Buf.withCapacity(n / 2 + 64);
    writeHeader(ref out, format, level);
    var d = Deflate.new(level);
    // in pieces, so positions stay small enough for the hash tables
    loop {
        var end = d.position() + 268435456;
        if end >= n { end = n; }
        ref d.run(src, end, end == n, ref out);
        if end == n { break; }
    }
    writeTrailer(ref out, format, src, n, 0);
    ref out.take()
}

// decompress decodes a whole stream. Bytes after its end are an error,
// except further members of a gzip file, which are decoded in turn.
fn decompress(view List<u8> data, Format format = Format.Raw) : List<u8> ! DecodeError unsafe {
    let src = data.asSlice().data();
    let n = data.len;
    var pos = 0;
    var out = Buf.withCapacity(n * 3 + 1024);
    var inf = Inflate.new();
    loop {
        let start = out.len();
        if format != Format.Raw {
            let h = readHeader(format, mem.offset(src, pos), n - pos)?;
            if h == 0 { return DecodeError.TooShort; }
            pos += h;
        }
        ref inf.reset();
        loop {
            var o = out.len();
            let st = ref inf.run(src, ref pos, n, true, out.data(), ref o, out.len() + out.room())?;
            ref out.setLen(o);
            if st == ST_DONE { break; }
            ref out.reserve(out.len() + OUT_MARGIN);
        }
        if format != Format.Raw {
            let t = checkTrailer(format, mem.offset(src, pos), n - pos, mem.offset(out.data(), start), out.len() - start, 0, 0)?;
            if t == 0 { return DecodeError.TooShort; }
            pos += t;
        }
        if pos == n { break; }
        if format == Format.Gzip && n - pos >= 2 && src[pos] == 0x1f && src[pos + 1] == 0x8b { continue; }
        return DecodeError.BadData;
    }
    ref out.take()
}

// decompressMax decodes a whole stream as decompress does, but never more
// than limit bytes of output: it gives null as soon as the stream would
// decode to more, without decoding the rest (or checking its trailer), so
// a small input that expands enormously costs no more than limit bytes.
// sizeHint, the size a container says the output has (a zip entry's),
// sizes the output buffer at once when it is plausible for the input.
fn decompressMax(Slice<u8> data, int limit, Format format = Format.Raw, int sizeHint = -1) : List<u8>? ! DecodeError unsafe {
    let src = data.data();
    let n = data.len();
    var pos = 0;
    // run stops once fewer than OUT_MARGIN bytes of room are left, so with
    // room to most it stops (or ends) only past limit
    let most = limit > int.max - 2 * OUT_MARGIN ? int.max - OUT_MARGIN : limit + 1 + OUT_MARGIN;
    // a hint is trusted only as far as the input could plausibly expand
    var first = sizeHint >= 0 && sizeHint <= n * 16 + 65536 ? sizeHint + OUT_MARGIN : n * 3 + 1024;
    if first > most { first = most; }
    var out = Buf.withCapacity(first);
    var inf = Inflate.new();
    loop {
        let start = out.len();
        if format != Format.Raw {
            let h = readHeader(format, mem.offset(src, pos), n - pos)?;
            if h == 0 { return DecodeError.TooShort; }
            pos += h;
        }
        ref inf.reset();
        loop {
            var o = out.len();
            var cap = out.len() + out.room();
            if cap > most { cap = most; }
            let st = ref inf.run(src, ref pos, n, true, out.data(), ref o, cap)?;
            ref out.setLen(o);
            if o > limit { return null; }
            if st == ST_DONE { break; }
            ref out.reserve(out.len() + OUT_MARGIN);
        }
        if format != Format.Raw {
            let t = checkTrailer(format, mem.offset(src, pos), n - pos, mem.offset(out.data(), start), out.len() - start, 0, 0)?;
            if t == 0 { return DecodeError.TooShort; }
            pos += t;
        }
        if pos == n { break; }
        if format == Format.Gzip && n - pos >= 2 && src[pos] == 0x1f && src[pos + 1] == 0x8b { continue; }
        return DecodeError.BadData;
    }
    ref out.take()
}

// ---------------------------------------------------------------- framing

fn writeHeader(ref Buf out, Format format, int level) {
    match format {
        Raw => { },
        Zlib => {
            // FLEVEL tells decoders roughly how hard the encoder tried
            let lv = level <= 1 ? 0 : level <= 5 ? 1 : level == 6 ? 2 : 3;
            let flg = lv << 6;
            ref out.push(0x78);
            ref out.push(u8(flg + 31 - (0x7800 + flg) % 31));
        },
        Gzip => {
            // no name or time, OS "unknown", so output is the same everywhere
            ref out.push(0x1f);
            ref out.push(0x8b);
            ref out.push(8);
            for i in 0..5 { ref out.push(0); }
            ref out.push(level >= 9 ? 2 : level == 1 ? 4 : 0);
            ref out.push(255);
        },
    }
}

// writeTrailer appends the check value; for one-shot data it is computed
// over src[0..n), for streams it is passed in (n < 0).
fn writeTrailer(ref Buf out, Format format, *u8 src, int n, u32 check, int size = 0) unsafe {
    match format {
        Raw => { },
        Zlib => { ref out.put32be(n >= 0 ? adler32Raw(1, src, n) : check); },
        Gzip => {
            ref out.put32le(n >= 0 ? crc32Raw(0, src, n) : check);
            ref out.put32le(u32.wrap(n >= 0 ? n : size));
        },
    }
}

// readHeader parses a zlib or gzip header at src[0..n): its length, or 0
// if it doesn't fit in n bytes yet.
fn readHeader(Format format, *u8 src, int n) : int ! DecodeError unsafe {
    if format == Format.Zlib {
        if n < 2 { return 0; }
        let cmf = int(src[0]);
        let flg = int(src[1]);
        if (cmf & 15) != 8 || (cmf >> 4) > 7 || (cmf * 256 + flg) % 31 != 0 { return DecodeError.BadData; }
        // a preset dictionary is not supported
        if (flg & 0x20) != 0 { return DecodeError.BadData; }
        return 2;
    }
    if n < 10 { return 0; }
    if src[0] != 0x1f || src[1] != 0x8b || src[2] != 8 { return DecodeError.BadData; }
    let flg = int(src[3]);
    if (flg & 0xE0) != 0 { return DecodeError.BadData; }
    var p = 10;
    if (flg & 4) != 0 {
        if n < p + 2 { return 0; }
        p += 2 + (int(src[p]) | (int(src[p + 1]) << 8));
        if n < p { return 0; }
    }
    // the name, then the comment: zero-terminated
    for bit in [8, 16] {
        if (flg & bit) != 0 {
            while p < n && src[p] != 0 { p += 1; }
            if p >= n { return 0; }
            p += 1;
        }
    }
    if (flg & 2) != 0 {
        if n < p + 2 { return 0; }
        let want = crc32Raw(0, src, p) & 0xFFFF;
        if (int(src[p]) | (int(src[p + 1]) << 8)) != int(want) { return DecodeError.BadData; }
        p += 2;
    }
    p
}

// checkTrailer checks the trailer at src[0..n) against the output (data,
// len), or against check and size when data is null: its length, or 0 if
// it doesn't fit yet.
fn checkTrailer(Format format, *u8 src, int n, *u8 data, int len, u32 check, int size) : int ! DecodeError unsafe {
    if format == Format.Zlib {
        if n < 4 { return 0; }
        let want = mem.isNull(data) ? check : adler32Raw(1, data, len);
        let got = (u32(src[0]) << 24) | (u32(src[1]) << 16) | (u32(src[2]) << 8) | u32(src[3]);
        if got != want { return DecodeError.BadData; }
        return 4;
    }
    if n < 8 { return 0; }
    let want = mem.isNull(data) ? check : crc32Raw(0, data, len);
    let total = u32.wrap(mem.isNull(data) ? size : len);
    if load32le(src, 0) != want || load32le(src, 4) != total { return DecodeError.BadData; }
    8
}

// ---------------------------------------------------------------- streams

// Inflater decodes a stream a chunk at a time:
//
//   var inf = deflate.Inflater.new(deflate.Format.Gzip);
//   for chunk in chunks { consume(ref inf.write(chunk)?); }
//   ref inf.finish()?;
//
// It keeps the last 32 KiB of output (the window) and any input it could
// not use yet.
//
// Bytes after the end of the stream are an error, except further gzip
// members. With keepRest the Inflater instead stops at the end of the
// first stream (or gzip member) and keeps what follows for the caller,
// which rest() hands back; RFC 7692 messages, which may end in a final
// block followed by the 00 00 ff ff the receiver appends, need that.
struct Inflater {
    priv Format format;
    priv Inflate core;
    priv int stage = 0;        // 0 header, 1 data, 2 trailer, 3 ended
    priv Buf pending;          // input not consumed yet
    priv Buf win;              // recent output, the window for matches
    priv u32 check = 0;
    priv int size = 0;
    priv bool keepRest = false;
}

impl Inflater {
    fn new(Format format = Format.Raw, bool keepRest = false) : Inflater {
        Inflater { format: format, core: Inflate.new(), pending: Buf.new(), win: Buf.new(), keepRest: keepRest }
    }

    // done reports whether the stream has ended.
    fn done(view self) : bool { self.stage == 3 }

    // write feeds the next chunk and returns the bytes it decodes to.
    fn write(ref self, view List<u8> chunk) : List<u8> ! DecodeError unsafe {
        let out = ref self.writeLimited(chunk, -1)?;
        out ?? List<u8>()
    }

    // writeMax feeds the next chunk and returns the bytes it decodes to, or
    // null as soon as the output from this chunk would exceed limit.
    fn writeMax(ref self, view List<u8> chunk, int limit) : List<u8>? ! DecodeError unsafe {
        ref self.writeLimited(chunk, limit)
    }

    priv fn writeLimited(ref self, view List<u8> chunk, int limit) : List<u8>? ! DecodeError unsafe {
        ref self.pending.writeList(chunk);
        let src = self.pending.data();
        let n = self.pending.len();
        var pos = 0;
        let start = self.win.len();
        let most = limit >= 0 ? (limit > int.max - 2 * OUT_MARGIN - start ? int.max - OUT_MARGIN : start + limit + 1 + OUT_MARGIN) : -1;
        loop {
            if self.stage == 0 {
                if self.format != Format.Raw {
                    let h = readHeader(self.format, mem.offset(src, pos), n - pos)?;
                    if h == 0 { break; }
                    pos += h;
                }
                ref self.core.reset();
                self.check = self.format == Format.Zlib ? 1 : 0;
                self.size = 0;
                self.stage = 1;
            }
            if self.stage == 1 {
                var st = ST_DONE;
                loop {
                    let mark = self.win.len();
                    var o = mark;
                    var cap = self.win.len() + self.win.room();
                    if most >= 0 && cap > most { cap = most; }
                    st = ref self.core.run(src, ref pos, n, false, self.win.data(), ref o, cap)?;
                    ref self.win.setLen(o);
                    let p = mem.offset(self.win.data(), mark);
                    if self.format == Format.Zlib { self.check = adler32Raw(self.check, p, o - mark); }
                    if self.format == Format.Gzip { self.check = crc32Raw(self.check, p, o - mark); }
                    self.size += o - mark;
                    if limit >= 0 && o - start > limit { return null; }
                    if st != ST_OUTPUT { break; }
                    ref self.win.reserve(self.win.len() + OUT_MARGIN);
                }
                if st == ST_INPUT { break; }
                self.stage = self.format == Format.Raw ? 3 : 2;
            }
            if self.stage == 2 {
                let t = checkTrailer(self.format, mem.offset(src, pos), n - pos, mem.null<u8>(), 0, self.check, self.size)?;
                if t == 0 { break; }
                pos += t;
                self.stage = 3;
            }
            // ended: only another gzip member may follow, unless the rest is kept
            if pos == n || self.keepRest { break; }
            if self.format != Format.Gzip || src[pos] != 0x1f { return DecodeError.BadData; }
            if n - pos < 2 { break; }
            if src[pos + 1] != 0x8b { return DecodeError.BadData; }
            self.stage = 0;
        }
        ref self.pending.discard(pos);
        let out = self.win.copyRange(start, self.win.len());
        // keep the window, trimming only now and then
        if self.win.len() > 4 * WSIZE { ref self.win.discard(self.win.len() - WSIZE); }
        out
    }

    // finish checks that the stream ended with the input given so far
    // (and, without keepRest, that nothing followed it).
    fn finish(ref self) : void ! DecodeError {
        if self.stage != 3 { return DecodeError.TooShort; }
        if self.pending.len() > 0 && !self.keepRest { return DecodeError.BadData; }
    }

    // rest takes the input given after the end of the stream, with
    // keepRest; it is empty until the stream has ended.
    fn rest(ref self) : List<u8> unsafe {
        if self.stage != 3 { return List<u8>(); }
        ref self.pending.take()
    }
}

// Deflater encodes a stream a chunk at a time:
//
//   var def = deflate.Deflater.new(deflate.Format.Gzip, 6);
//   for chunk in chunks { send(ref def.write(chunk)); }
//   send(ref def.finish());
//
// write returns what is ready so far, often nothing for small chunks;
// finish returns the rest and the trailer.
struct Deflater {
    priv Format format;
    priv Deflate core;
    priv Buf win;              // the window and input not compressed yet
    priv Buf out;
    priv u32 check = 0;
    priv int size = 0;
    priv bool finished = false;
}

impl Deflater {
    fn new(Format format = Format.Raw, int level = 6) : Deflater {
        var d = Deflater { format: format, core: Deflate.new(level), win: Buf.new(), out: Buf.new() };
        writeHeader(ref d.out, format, level);
        d.check = format == Format.Zlib ? 1 : 0;
        d
    }

    fn write(ref self, view List<u8> chunk) : List<u8> unsafe {
        if self.finished { panic("deflate: write after finish"); }
        let p = chunk.asSlice().data();
        if self.format == Format.Zlib { self.check = adler32Raw(self.check, p, chunk.len); }
        if self.format == Format.Gzip { self.check = crc32Raw(self.check, p, chunk.len); }
        self.size += chunk.len;
        ref self.win.write(p, chunk.len);
        ref self.core.run(self.win.data(), self.win.len(), false, ref self.out);
        // drop what the encoder no longer needs once it is worth the move
        let keep = self.core.keepFrom();
        if keep >= 4 * WSIZE {
            ref self.win.discard(keep);
            ref self.core.shift(keep, true);
        }
        ref self.out.take()
    }

    fn finish(ref self) : List<u8> unsafe {
        if !self.finished {
            ref self.core.run(self.win.data(), self.win.len(), true, ref self.out);
            writeTrailer(ref self.out, self.format, mem.null<u8>(), -1, self.check, self.size);
            self.finished = true;
        }
        ref self.out.take()
    }
}
