// PNG decoding and encoding for Image.
//
//   let img = Image.loadPng("sprite.png")?;     // any PNG, as RGBA8
//   ref img.savePng("out.png")?;                 // RGB8, or RGBA8 if any pixel is translucent
//
// Decoding takes every colour type and bit depth (1, 2, 4, 8, 16; 16-bit
// samples keep their high byte), palettes, tRNS transparency and Adam7
// interlacing, and checks every chunk's CRC. Ancillary chunks other than
// tRNS (gamma, text, ...) are skipped.

import std.io.fs;
import std.io.compression.deflate;

enum PngError {
    from fs.IoError,
    NotPng,               // the signature is missing
    BadChunk(str what),   // a chunk is cut short, misplaced or malformed
    BadCrc(str chunk),    // a chunk's CRC-32 does not match its contents
    BadHeader,            // IHDR has an invalid size, depth or colour type
    BadData,              // the image data does not inflate to the image
    Unsupported(str chunk),   // an unknown critical chunk
    TooLarge,             // more than 2^28 pixels
}

// PngColor picks what encodePng writes.
enum PngColor {
    Auto,   // RGB8 when every pixel is opaque, else RGBA8
    Rgb,    // RGB8, dropping alpha
    Rgba,   // RGBA8
}

const PNG_MAX_PIXELS = 268435456;

impl Image {
    // decodePng decodes a PNG file's bytes.
    fn decodePng(view List<u8> data) : Image ! PngError { pngDecode(data) }

    // loadPng reads and decodes a PNG file.
    fn loadPng(str path) : Image ! PngError {
        let bytes = fs.read(path)?;
        pngDecode(bytes)
    }

    // encodePng encodes the image as PNG, choosing a filter per row and
    // compressing at level (0-9).
    fn encodePng(view self, PngColor color = PngColor.Auto, int level = 6) : List<u8> { pngEncode(self, color, level) }

    // savePng writes the image as a PNG file.
    fn savePng(view self, str path, PngColor color = PngColor.Auto, int level = 6) : void ! fs.IoError {
        fs.writeBytes(path, pngEncode(self, color, level))
    }

    // rgba is the pixels as bytes, four per pixel, row by row.
    fn rgba(view self) : List<u8> unsafe {
        let n = self.w * self.h * 4;
        let p = mem.alloc<u8>(n);
        mem.copy(p, mem.cast<u8>(self.pixels.asSlice().data()), n);
        List<u8>.fromRaw(p, n, n)
    }

    // fromRgba makes an image from four bytes per pixel, row by row.
    fn fromRgba(int w, int h, view List<u8> bytes) : Image unsafe {
        if w < 0 || h < 0 || bytes.len != w * h * 4 { panic("fromRgba: {bytes.len} bytes for a {w}x{h} image"); }
        let px = mem.alloc<Color>(w * h);
        mem.copy(mem.cast<u8>(px), bytes.asSlice().data(), w * h * 4);
        Image { w: w, h: h, pixels: List<Color>.fromRaw(px, w * h, w * h) }
    }
}

fn be32(*u8 p, int i) : int unsafe {
    (int(p[i]) << 24) | (int(p[i + 1]) << 16) | (int(p[i + 2]) << 8) | int(p[i + 3])
}

fn chunkName(*u8 p, int i) : str unsafe {
    var b = StrBuf.new();
    for k in 0..4 {
        let c = p[i + k];
        ref b.writeByte(c >= 32 && c < 127 ? c : 63);
    }
    ref b.take()
}

// Adam7: pass k starts at (X0, Y0) and steps by (DX, DY).
fn adamX0(int k) : int { k == 1 ? 4 : k == 3 ? 2 : k == 5 ? 1 : 0 }
fn adamY0(int k) : int { k == 2 ? 4 : k == 4 ? 2 : k == 6 ? 1 : 0 }
fn adamDX(int k) : int { k <= 1 ? 8 : k <= 3 ? 4 : k <= 5 ? 2 : 1 }
fn adamDY(int k) : int { k <= 2 ? 8 : k <= 4 ? 4 : k <= 6 ? 2 : 1 }

struct PngHeader {
    int w;
    int h;
    int depth;
    int ctype;
    bool interlaced;
    int channels;
}

fn pngDecode(view List<u8> data) : Image ! PngError unsafe {
    let src = data.asSlice().data();
    let n = data.len;
    if n < 8 || src[0] != 137 || src[1] != 80 || src[2] != 78 || src[3] != 71 || src[4] != 13 || src[5] != 10 || src[6] != 26 || src[7] != 10 {
        return PngError.NotPng;
    }
    var hdr = PngHeader { w: 0, h: 0, depth: 0, ctype: 0, interlaced: false, channels: 0 };
    var haveHeader = false;
    var palette = List<Color>();
    var trns = List<u8>();
    var idat = deflate.Buf.new();
    var idatDone = false;
    var ended = false;
    var pos = 8;
    while !ended {
        if n - pos < 12 { return PngError.BadChunk("file ends inside a chunk"); }
        let len = be32(src, pos);
        if len < 0 || len > n - pos - 12 { return PngError.BadChunk("chunk length past the end of the file"); }
        let name = chunkName(src, pos + 4);
        let crc = u32(be32(src, pos + 8 + len));
        if deflate.crc32Raw(0, mem.offset(src, pos + 4), len + 4) != crc { return PngError.BadCrc(name); }
        let d = pos + 8;
        if !haveHeader && name != "IHDR" { return PngError.BadChunk("IHDR is not first"); }
        if name == "IHDR" {
            if haveHeader || len != 13 { return PngError.BadChunk("IHDR"); }
            hdr = pngHeader(src, d)?;
            haveHeader = true;
        } else if name == "PLTE" {
            if len % 3 != 0 || len / 3 > 256 || len == 0 || idat.len() > 0 { return PngError.BadChunk("PLTE"); }
            for i in 0..len / 3 { ref palette.push(Color { r: src[d + 3 * i], g: src[d + 3 * i + 1], b: src[d + 3 * i + 2] }); }
        } else if name == "tRNS" {
            if idat.len() > 0 { return PngError.BadChunk("tRNS after IDAT"); }
            for i in 0..len { ref trns.push(src[d + i]); }
        } else if name == "IDAT" {
            if idatDone { return PngError.BadChunk("IDAT chunks are not consecutive"); }
            ref idat.write(mem.offset(src, d), len);
        } else if name == "IEND" {
            ended = true;
        } else {
            if idat.len() > 0 { idatDone = true; }
            // bit 5 of the first letter is clear for critical chunks
            if (src[pos + 4] & 32) == 0 { return PngError.Unsupported(name); }
        }
        if name != "IDAT" && idat.len() > 0 { idatDone = true; }
        pos += 12 + len;
    }
    if idat.len() == 0 { return PngError.BadChunk("no IDAT"); }
    if hdr.ctype == 3 && palette.len == 0 { return PngError.BadChunk("no PLTE for a palette image"); }

    // the filtered scanlines of every pass, back to back
    let bpp = hdr.channels * hdr.depth;
    var rawSize = 0;
    for k in 0..7 {
        if !hdr.interlaced && k > 0 { break; }
        let pw = hdr.interlaced ? (hdr.w - adamX0(k) + adamDX(k) - 1) / adamDX(k) : hdr.w;
        let ph = hdr.interlaced ? (hdr.h - adamY0(k) + adamDY(k) - 1) / adamDY(k) : hdr.h;
        if pw > 0 && ph > 0 { rawSize += ph * (1 + (pw * bpp + 7) / 8); }
    }
    let raw = match deflate.decompress(ref idat.take(), deflate.Format.Zlib) {
        Ok(r) => r,
        Err(e) => { return PngError.BadData; },
    };
    if raw.len < rawSize { return PngError.BadData; }

    let total = hdr.w * hdr.h;
    let px = mem.alloc<Color>(total);
    if mem.isNull(px) { return PngError.TooLarge; }
    var img = Image { w: hdr.w, h: hdr.h, pixels: List<Color>.fromRaw(px, total, total) };
    let out = mem.cast<u8>(px);
    let rp = raw.asSlice().data();
    // the transparent colour of a grey or RGB image, at the image's depth
    var key0 = -1;
    var key1 = -1;
    var key2 = -1;
    if hdr.ctype == 0 && trns.len >= 2 { key0 = (int(trns[0]) << 8) | int(trns[1]); }
    if hdr.ctype == 2 && trns.len >= 6 {
        key0 = (int(trns[0]) << 8) | int(trns[1]);
        key1 = (int(trns[2]) << 8) | int(trns[3]);
        key2 = (int(trns[4]) << 8) | int(trns[5]);
    }
    var pal = List<Color>();
    if hdr.ctype == 3 {
        for i in 0..256 {
            if i < palette.len {
                var c = palette[i];
                if i < trns.len { c.a = trns[i]; }
                ref pal.push(c);
            } else {
                ref pal.push(Color { r: 0, g: 0, b: 0 });
            }
        }
    }
    let pp = mem.cast<u8>(pal.asSlice().data());
    let filterBpp = bpp >= 8 ? bpp / 8 : 1;
    var off = 0;
    for k in 0..7 {
        if !hdr.interlaced && k > 0 { break; }
        let x0 = hdr.interlaced ? adamX0(k) : 0;
        let y0 = hdr.interlaced ? adamY0(k) : 0;
        let dx = hdr.interlaced ? adamDX(k) : 1;
        let dy = hdr.interlaced ? adamDY(k) : 1;
        let pw = (hdr.w - x0 + dx - 1) / dx;
        let ph = (hdr.h - y0 + dy - 1) / dy;
        if pw <= 0 || ph <= 0 { continue; }
        let stride = (pw * bpp + 7) / 8;
        for row in 0..ph {
            let line = mem.offset(rp, off + 1);
            let prior = row == 0 ? mem.null<u8>() : mem.offset(rp, off + 1 - (stride + 1));
            if !unfilter(int(rp[off]), line, prior, stride, filterBpp) { return PngError.BadData; }
            let y = y0 + row * dy;
            if !hdr.interlaced && hdr.depth == 8 && (hdr.ctype == 6 || (hdr.ctype == 2 && key0 < 0)) {
                // the common cases, a row at a time
                let o = mem.offset(out, 4 * y * hdr.w);
                if hdr.ctype == 6 {
                    mem.copy(o, line, stride);
                } else {
                    for col in 0..pw {
                        o[4 * col] = line[3 * col];
                        o[4 * col + 1] = line[3 * col + 1];
                        o[4 * col + 2] = line[3 * col + 2];
                        o[4 * col + 3] = 255;
                    }
                }
                off += stride + 1;
                continue;
            }
            for col in 0..pw {
                let o = 4 * (y * hdr.w + x0 + col * dx);
                if !pngPixel(hdr, line, col, pp, key0, key1, key2, mem.offset(out, o)) { return PngError.BadData; }
            }
            off += stride + 1;
        }
    }
    img
}

fn pngHeader(*u8 src, int d) : PngHeader ! PngError unsafe {
    let w = be32(src, d);
    let h = be32(src, d + 4);
    let depth = int(src[d + 8]);
    let ctype = int(src[d + 9]);
    if w <= 0 || h <= 0 { return PngError.BadHeader; }
    if src[d + 10] != 0 || src[d + 11] != 0 || src[d + 12] > 1 { return PngError.BadHeader; }
    let channels = match ctype {
        0 => 1,
        2 => 3,
        3 => 1,
        4 => 2,
        6 => 4,
        _ => 0,
    };
    if channels == 0 { return PngError.BadHeader; }
    let okDepth = match ctype {
        0 => depth == 1 || depth == 2 || depth == 4 || depth == 8 || depth == 16,
        3 => depth == 1 || depth == 2 || depth == 4 || depth == 8,
        _ => depth == 8 || depth == 16,
    };
    if !okDepth { return PngError.BadHeader; }
    if w > PNG_MAX_PIXELS / h { return PngError.TooLarge; }
    PngHeader { w: w, h: h, depth: depth, ctype: ctype, interlaced: src[d + 12] == 1, channels: channels }
}

// unfilter undoes one scanline's filter in place; prior is the previous
// line of the pass (already unfiltered) or null for the first.
fn unfilter(int filter, *u8 line, *u8 prior, int n, int bpp) : bool unsafe {
    let first = mem.isNull(prior);
    match filter {
        0 => { },
        1 => {
            for i in bpp..n { line[i] = line[i] + line[i - bpp]; }
        },
        2 => {
            if !first { for i in 0..n { line[i] = line[i] + prior[i]; } }
        },
        3 => {
            for i in 0..n {
                let a = i >= bpp ? int(line[i - bpp]) : 0;
                let b = first ? 0 : int(prior[i]);
                line[i] = line[i] + u8.wrap((a + b) >> 1);
            }
        },
        4 => {
            for i in 0..n {
                let a = i >= bpp ? int(line[i - bpp]) : 0;
                let b = first ? 0 : int(prior[i]);
                let c = i >= bpp && !first ? int(prior[i - bpp]) : 0;
                line[i] = line[i] + u8.wrap(paeth(a, b, c));
            }
        },
        _ => { return false; },
    }
    true
}

fn paeth(int a, int b, int c) : int {
    let p = a + b - c;
    let pa = (p - a).abs();
    let pb = (p - b).abs();
    let pc = (p - c).abs();
    if pa <= pb && pa <= pc { return a; }
    if pb <= pc { return b; }
    c
}

// sample is sample i of a scanline at the given bit depth (8 and 16 read
// one and two bytes).
fn sample(*u8 line, int i, int depth) : int unsafe {
    if depth == 8 { return int(line[i]); }
    if depth == 16 { return (int(line[2 * i]) << 8) | int(line[2 * i + 1]); }
    let perByte = 8 / depth;
    let byte = int(line[i / perByte]);
    let shift = 8 - depth * (i % perByte + 1);
    (byte >> shift) & ((1 << depth) - 1)
}

// to8 scales a sample to 8 bits: low depths repeat their bits, 16 keeps
// the high byte.
fn to8(int v, int depth) : u8 {
    match depth {
        1 => u8.wrap(v * 255),
        2 => u8.wrap(v * 85),
        4 => u8.wrap(v * 17),
        16 => u8.wrap(v >> 8),
        _ => u8.wrap(v),
    }
}

// pngPixel writes pixel col of a scanline as RGBA8 at o.
fn pngPixel(view PngHeader hdr, *u8 line, int col, *u8 pal, int key0, int key1, int key2, *u8 o) : bool unsafe {
    let d = hdr.depth;
    match hdr.ctype {
        0 => {
            let v = sample(line, col, d);
            let g = to8(v, d);
            o[0] = g;
            o[1] = g;
            o[2] = g;
            o[3] = v == key0 ? 0 : 255;
        },
        2 => {
            let r = sample(line, 3 * col, d);
            let g = sample(line, 3 * col + 1, d);
            let b = sample(line, 3 * col + 2, d);
            o[0] = to8(r, d);
            o[1] = to8(g, d);
            o[2] = to8(b, d);
            o[3] = r == key0 && g == key1 && b == key2 ? 0 : 255;
        },
        3 => {
            let i = sample(line, col, d);
            for k in 0..4 { o[k] = pal[4 * i + k]; }
        },
        4 => {
            o[0] = to8(sample(line, 2 * col, d), d);
            o[1] = o[0];
            o[2] = o[0];
            o[3] = to8(sample(line, 2 * col + 1, d), d);
        },
        _ => {
            for k in 0..4 { o[k] = to8(sample(line, 4 * col + k, d), d); }
        },
    }
    true
}

// ---------------------------------------------------------------- encoding

// filterRow filters a row one way into t and returns the sum of its
// bytes taken as signed, the smaller the likelier to compress well.
fn filterRow(int f, *u8 cur, *u8 prior, *u8 t, int n, int bpp) : int unsafe {
    let first = mem.isNull(prior);
    if f == 0 || (f == 2 && first) {
        mem.copy(t, cur, n);
    } else if f == 1 || (f == 4 && first) {
        // with no prior row, Paeth predicts from the left
        for i in 0..bpp { t[i] = cur[i]; }
        for i in bpp..n { t[i] = cur[i] - cur[i - bpp]; }
    } else if f == 2 {
        for i in 0..n { t[i] = cur[i] - prior[i]; }
    } else if f == 3 {
        for i in 0..n {
            let a = i >= bpp ? int(cur[i - bpp]) : 0;
            let b = first ? 0 : int(prior[i]);
            t[i] = cur[i] - u8.wrap((a + b) >> 1);
        }
    } else {
        for i in 0..bpp { t[i] = cur[i] - prior[i]; }
        for i in bpp..n { t[i] = cur[i] - u8.wrap(paeth(int(cur[i - bpp]), int(prior[i]), int(prior[i - bpp]))); }
    }
    var sum = 0;
    for i in 0..n {
        let v = int(t[i]);
        sum += v < 128 ? v : 256 - v;
    }
    sum
}

fn putChunk(ref deflate.Buf out, str name, *u8 data, int len) unsafe {
    ref out.put32be(u32(len));
    let start = out.len();
    ref out.write(core.strData(name), 4);
    ref out.write(data, len);
    ref out.put32be(deflate.crc32Raw(0, mem.offset(out.data(), start), len + 4));
}

fn pngEncode(view Image img, PngColor color, int level) : List<u8> unsafe {
    let px = mem.cast<u8>(img.pixels.asSlice().data());
    let total = img.w * img.h;
    var alpha = false;
    match color {
        Auto => { for i in 0..total { if px[4 * i + 3] != 255 { alpha = true; break; } } },
        Rgb => { },
        Rgba => { alpha = true; },
    }
    let bpp = alpha ? 4 : 3;
    let stride = img.w * bpp;
    // each row filtered all five ways; the one with the smallest sum of
    // absolute (signed) bytes goes in, libpng's usual heuristic
    var filtered = deflate.Buf.withCapacity(img.h * (stride + 1));
    var cur = List<u8>.withCapacity(stride);
    var prev = List<u8>.withCapacity(stride);
    for i in 0..stride {
        ref cur.push(0);
        ref prev.push(0);
    }
    var cand = List<u8>.withCapacity(5 * stride);
    for i in 0..5 * stride { ref cand.push(0); }
    let cp = cur.asSlice().data();
    let pp = prev.asSlice().data();
    let tp = cand.asSlice().data();
    for y in 0..img.h {
        let row = mem.offset(px, 4 * y * img.w);
        if alpha {
            mem.copy(cp, row, stride);
        } else {
            for x in 0..img.w {
                cp[3 * x] = row[4 * x];
                cp[3 * x + 1] = row[4 * x + 1];
                cp[3 * x + 2] = row[4 * x + 2];
            }
        }
        var bestF = 0;
        var bestSum = -1;
        for f in 0..5 {
            let sum = filterRow(f, cp, y > 0 ? pp : mem.null<u8>(), mem.offset(tp, f * stride), stride, bpp);
            if bestSum < 0 || sum < bestSum {
                bestSum = sum;
                bestF = f;
            }
        }
        ref filtered.push(u8(bestF));
        ref filtered.write(mem.offset(tp, bestF * stride), stride);
        mem.copy(pp, cp, stride);
    }
    var out = deflate.Buf.withCapacity(filtered.len() / 2 + 128);
    let sig = [137, 80, 78, 71, 13, 10, 26, 10];
    for b in sig { ref out.push(u8(b)); }
    var ihdr = deflate.Buf.new();
    ref ihdr.put32be(u32(img.w));
    ref ihdr.put32be(u32(img.h));
    ref ihdr.push(8);
    ref ihdr.push(alpha ? 6 : 2);
    ref ihdr.push(0);
    ref ihdr.push(0);
    ref ihdr.push(0);
    putChunk(ref out, "IHDR", ihdr.data(), ihdr.len());
    let z = deflate.compress(ref filtered.take(), level, deflate.Format.Zlib);
    putChunk(ref out, "IDAT", z.asSlice().data(), z.len);
    putChunk(ref out, "IEND", mem.null<u8>(), 0);
    ref out.take()
}
