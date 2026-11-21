// png: PNG decoding and encoding as Go's image/png does it, for icons. A
// decoded image is returned already drawn as Go's draw.Draw(Src) draws it
// into an *image.RGBA (alpha-premultiplied 8-bit RGBA), which is the only
// use icons make of it; encode writes an *image.RGBA the way png.Encoder
// does (truecolor or truecolor-alpha, the minimum-sum-of-absolute-
// differences filter per row, zlib at the given level, 32 KB IDAT chunks).

import util;
import std.io.compression.zlib;
import micon.flate;

const CT_GRAYSCALE = 0;
const CT_TRUECOLOR = 2;
const CT_PALETTED = 3;
const CT_GRAYSCALE_ALPHA = 4;
const CT_TRUECOLOR_ALPHA = 6;

// Image is width x height pixels of alpha-premultiplied RGBA bytes.
struct Image {
    int w;
    int h;
    List<u8> pix;
}

fn newImage(int w, int h) : Image {
    var pix = List<u8>.withCapacity(4 * w * h);
    var i = 0;
    while i < 4 * w * h {
        ref pix.push(u8(0));
        i += 1;
    }
    Image { w: w, h: h, pix: pix }
}

fn be32(view List<u8> b, int o) : int { (int(b[o]) << 24) | (int(b[o + 1]) << 16) | (int(b[o + 2]) << 8) | int(b[o + 3]) }

fn crcTable() : List<int> {
    var t = List<int>.withCapacity(256);
    var n = 0;
    while n < 256 {
        var c = n;
        var k = 0;
        while k < 8 {
            if c & 1 != 0 { c = 3988292384 ^ (c >> 1); } else { c = c >> 1; }
            k += 1;
        }
        ref t.push(c);
        n += 1;
    }
    t
}

// crc32 is the IEEE CRC of b[lo:hi] continuing from crc.
fn crc32(view List<int> tab, int crc0, view List<u8> b, int lo, int hi) : int {
    var c = crc0 ^ 4294967295;
    var i = lo;
    while i < hi {
        c = tab[(c ^ int(b[i])) & 255] ^ (c >> 8);
        i += 1;
    }
    c ^ 4294967295
}

// Pixel conversions to premultiplied 8-bit RGBA (Go's draw paths).
fn putNRGBA8(ref Image img, int x, int y, int r, int g, int b, int a) {
    // drawNRGBASrc
    let sa = a * 257;
    let o = 4 * (y * img.w + x);
    img.pix[o] = u8(((r * sa / 255) >> 8) & 255);
    img.pix[o + 1] = u8(((g * sa / 255) >> 8) & 255);
    img.pix[o + 2] = u8(((b * sa / 255) >> 8) & 255);
    img.pix[o + 3] = u8((sa >> 8) & 255);
}

fn putRGBA8(ref Image img, int x, int y, int r, int g, int b, int a) {
    let o = 4 * (y * img.w + x);
    img.pix[o] = u8(r);
    img.pix[o + 1] = u8(g);
    img.pix[o + 2] = u8(b);
    img.pix[o + 3] = u8(a);
}

// putRGBA64 stores an RGBA64At value (premultiplied 16-bit) >> 8.
fn putRGBA64(ref Image img, int x, int y, int r, int g, int b, int a) { putRGBA8(ref img, x, y, r >> 8, g >> 8, b >> 8, a >> 8); }

fn putNRGBA64(ref Image img, int x, int y, int r, int g, int b, int a) {
    putRGBA64(ref img, x, y, r * a / 65535, g * a / 65535, b * a / 65535, a);
}

// Decoder state.
struct Dec {
    int width;
    int height;
    int depth;
    int ct;
    int interlace;
    // palette: rgba and whether the entry is NRGBA (from tRNS)
    List<int> palR;
    List<int> palG;
    List<int> palB;
    List<int> palA;
    List<bool> palN;
    int npal;
    bool useTransparent;
    List<int> transparent;
}

fn paeth(int a, int b, int c) : int {
    var pc = c;
    var pa = b - pc;
    var pb = a - pc;
    pc = pa + pb;
    if pa < 0 { pa = -pa; }
    if pb < 0 { pb = -pb; }
    if pc < 0 { pc = -pc; }
    if pa <= pb && pa <= pc { return a; }
    if pb <= pc { return b; }
    c
}

// decode reads a PNG file into premultiplied RGBA; err is set on failure
// (Go's error text).
fn decode(view List<u8> data, ref str err) : Image {
    let tab = crcTable();
    let hdr = [137, 80, 78, 71, 13, 10, 26, 10];
    if data.len() < 8 {
        err = "unexpected EOF";
        return newImage(0, 0);
    }
    var i = 0;
    while i < 8 {
        if int(data[i]) != hdr[i] {
            err = "png: invalid format: not a PNG file";
            return newImage(0, 0);
        }
        i += 1;
    }
    var d = Dec {
        width: 0, height: 0, depth: 0, ct: 0, interlace: 0, palR: util.ints(256, 0), palG: util.ints(256, 0), palB: util.ints(256, 0),
        palA: util.ints(256, 255), palN: util.bools(256, false), npal: 0, useTransparent: false, transparent: util.ints(6, 0),
    };
    var idat = List<u8>();
    var seenIHDR = false;
    var pos = 8;
    while true {
        if pos + 8 > data.len() {
            err = "unexpected EOF";
            return newImage(0, 0);
        }
        let length = be32(data, pos);
        let name = "{chr(data[pos + 4])}{chr(data[pos + 5])}{chr(data[pos + 6])}{chr(data[pos + 7])}";
        let body = pos + 8;
        if body + length + 4 > data.len() {
            err = "unexpected EOF";
            return newImage(0, 0);
        }
        let crc = crc32(tab, 0, data, pos + 4, body + length);
        if crc != be32(data, body + length) {
            err = "png: invalid format: invalid checksum";
            return newImage(0, 0);
        }
        pos = body + length + 4;
        if name == "IHDR" {
            if length != 13 {
                err = "png: invalid format: bad IHDR length";
                return newImage(0, 0);
            }
            d.width = be32(data, body);
            d.height = be32(data, body + 4);
            d.depth = int(data[body + 8]);
            d.ct = int(data[body + 9]);
            d.interlace = int(data[body + 12]);
            if d.width <= 0 || d.height <= 0 {
                err = "png: invalid format: non-positive dimension";
                return newImage(0, 0);
            }
            seenIHDR = true;
        } else if name == "PLTE" {
            let np = length / 3;
            i = 0;
            while i < np && i < 256 {
                d.palR[i] = int(data[body + 3 * i]);
                d.palG[i] = int(data[body + 3 * i + 1]);
                d.palB[i] = int(data[body + 3 * i + 2]);
                d.palA[i] = 255;
                i += 1;
            }
            d.npal = np;
        } else if name == "tRNS" {
            if d.ct == CT_PALETTED {
                i = 0;
                while i < length && i < 256 {
                    d.palA[i] = int(data[body + i]);
                    d.palN[i] = true;
                    i += 1;
                }
            } else {
                i = 0;
                while i < length && i < 6 {
                    d.transparent[i] = int(data[body + i]);
                    i += 1;
                }
                if d.ct == CT_GRAYSCALE {
                    if d.depth == 1 { d.transparent[1] = (d.transparent[1] * 255) & 255; }
                    if d.depth == 2 { d.transparent[1] = (d.transparent[1] * 85) & 255; }
                    if d.depth == 4 { d.transparent[1] = (d.transparent[1] * 17) & 255; }
                }
                d.useTransparent = true;
            }
        } else if name == "IDAT" {
            i = 0;
            while i < length {
                ref idat.push(data[body + i]);
                i += 1;
            }
        } else if name == "IEND" {
            break;
        }
    }
    if !seenIHDR {
        err = "png: invalid format: missing IHDR";
        return newImage(0, 0);
    }
    let raw = zlib.decompress(idat).or(List<u8>());
    var img = newImage(d.width, d.height);
    var rp = 0;
    if d.interlace == 0 {
        rp = readPass(d, raw, rp, ref img, d.width, d.height, 0, 0, 1, 1, ref err);
    } else {
        let xf = [8, 8, 4, 4, 2, 2, 1];
        let yf = [8, 8, 8, 4, 4, 2, 2];
        let xo = [0, 4, 0, 2, 0, 1, 0];
        let yo = [0, 0, 4, 0, 2, 0, 1];
        var p = 0;
        while p < 7 {
            let w = (d.width - xo[p] + xf[p] - 1) / xf[p];
            let h = (d.height - yo[p] + yf[p] - 1) / yf[p];
            if w > 0 && h > 0 { rp = readPass(d, raw, rp, ref img, w, h, xo[p], yo[p], xf[p], yf[p], ref err); }
            p += 1;
        }
    }
    img
}

fn chr(u8 b) : str {
    var sb = StrBuf.new();
    ref sb.writeByte(b);
    sb.str()
}

// readPass decodes one pass of w x h pixels from raw at rp, placing pixel
// (x, y) of the pass at (xo + x*xf, yo + y*yf); it returns the new rp.
fn readPass(view Dec d, view List<u8> raw, int rp0, ref Image img, int w, int h, int xo, int yo, int xf, int yf, ref str err) : int {
    var rp = rp0;
    var bitsPerPixel = d.depth;
    let ct = d.ct;
    if ct == CT_GRAYSCALE_ALPHA { bitsPerPixel = 2 * d.depth; }
    if ct == CT_TRUECOLOR { bitsPerPixel = 3 * d.depth; }
    if ct == CT_TRUECOLOR_ALPHA { bitsPerPixel = 4 * d.depth; }
    let bpp = (bitsPerPixel + 7) / 8;
    let rowSize = (bitsPerPixel * w + 7) / 8;
    var cdat = util.ints(rowSize, 0);
    var pdat = util.ints(rowSize, 0);
    var y = 0;
    while y < h {
        if rp + 1 + rowSize > raw.len() {
            err = "png: invalid format: not enough pixel data";
            return rp;
        }
        let ft = int(raw[rp]);
        var i = 0;
        while i < rowSize {
            cdat[i] = int(raw[rp + 1 + i]);
            i += 1;
        }
        rp += 1 + rowSize;
        if ft == 1 {
            i = bpp;
            while i < rowSize {
                cdat[i] = (cdat[i] + cdat[i - bpp]) & 255;
                i += 1;
            }
        } else if ft == 2 {
            i = 0;
            while i < rowSize {
                cdat[i] = (cdat[i] + pdat[i]) & 255;
                i += 1;
            }
        } else if ft == 3 {
            i = 0;
            while i < bpp && i < rowSize {
                cdat[i] = (cdat[i] + pdat[i] / 2) & 255;
                i += 1;
            }
            while i < rowSize {
                cdat[i] = (cdat[i] + (cdat[i - bpp] + pdat[i]) / 2) & 255;
                i += 1;
            }
        } else if ft == 4 {
            i = 0;
            while i < rowSize {
                var a = 0;
                var c = 0;
                if i >= bpp {
                    a = cdat[i - bpp];
                    c = pdat[i - bpp];
                }
                cdat[i] = (cdat[i] + paeth(a, pdat[i], c)) & 255;
                i += 1;
            }
        } else if ft != 0 {
            err = "png: invalid format: bad filter type";
            return rp;
        }
        var x = 0;
        while x < w {
            let px = xo + x * xf;
            let py = yo + y * yf;
            if ct == CT_GRAYSCALE && d.depth <= 8 {
                let ppb = 8 / d.depth;
                let b = cdat[x / ppb];
                let shift = 8 - d.depth * (x % ppb + 1);
                let v = (b >> shift) & ((1 << d.depth) - 1);
                let ycol = v * (255 / ((1 << d.depth) - 1));
                if d.useTransparent {
                    var acol = 255;
                    if ycol == d.transparent[1] { acol = 0; }
                    putNRGBA8(ref img, px, py, ycol, ycol, ycol, acol);
                } else {
                    putRGBA8(ref img, px, py, ycol, ycol, ycol, 255);
                }
            } else if ct == CT_GRAYSCALE {
                let ycol = (cdat[2 * x] << 8) | cdat[2 * x + 1];
                if d.useTransparent {
                    var acol = 65535;
                    if ycol == ((d.transparent[0] << 8) | d.transparent[1]) { acol = 0; }
                    putNRGBA64(ref img, px, py, ycol, ycol, ycol, acol);
                } else {
                    putRGBA64(ref img, px, py, ycol, ycol, ycol, 65535);
                }
            } else if ct == CT_GRAYSCALE_ALPHA && d.depth == 8 {
                let ycol = cdat[2 * x];
                putNRGBA8(ref img, px, py, ycol, ycol, ycol, cdat[2 * x + 1]);
            } else if ct == CT_GRAYSCALE_ALPHA {
                let ycol = (cdat[4 * x] << 8) | cdat[4 * x + 1];
                let acol = (cdat[4 * x + 2] << 8) | cdat[4 * x + 3];
                putNRGBA64(ref img, px, py, ycol, ycol, ycol, acol);
            } else if ct == CT_TRUECOLOR && d.depth == 8 {
                let r = cdat[3 * x];
                let g = cdat[3 * x + 1];
                let b = cdat[3 * x + 2];
                if d.useTransparent {
                    var a = 255;
                    if r == d.transparent[1] && g == d.transparent[3] && b == d.transparent[5] { a = 0; }
                    putNRGBA8(ref img, px, py, r, g, b, a);
                } else {
                    putRGBA8(ref img, px, py, r, g, b, 255);
                }
            } else if ct == CT_TRUECOLOR {
                let r = (cdat[6 * x] << 8) | cdat[6 * x + 1];
                let g = (cdat[6 * x + 2] << 8) | cdat[6 * x + 3];
                let b = (cdat[6 * x + 4] << 8) | cdat[6 * x + 5];
                if d.useTransparent {
                    var a = 65535;
                    if r == ((d.transparent[0] << 8) | d.transparent[1]) && g == ((d.transparent[2] << 8) | d.transparent[3]) && b == ((d.transparent[4] << 8) | d.transparent[5]) { a = 0; }
                    putNRGBA64(ref img, px, py, r, g, b, a);
                } else {
                    putRGBA64(ref img, px, py, r, g, b, 65535);
                }
            } else if ct == CT_PALETTED {
                let ppb = 8 / d.depth;
                let b = cdat[x / ppb];
                let shift = 8 - d.depth * (x % ppb + 1);
                let idx = (b >> shift) & ((1 << d.depth) - 1);
                let r = d.palR[idx];
                let g = d.palG[idx];
                let bb = d.palB[idx];
                let a = d.palA[idx];
                if d.palN[idx] {
                    // color.NRGBA's RGBA()
                    putRGBA64(ref img, px, py, r * 257 * a / 255, g * 257 * a / 255, bb * 257 * a / 255, a * 257);
                } else {
                    putRGBA8(ref img, px, py, r, g, bb, 255);
                }
            } else if ct == CT_TRUECOLOR_ALPHA && d.depth == 8 {
                putNRGBA8(ref img, px, py, cdat[4 * x], cdat[4 * x + 1], cdat[4 * x + 2], cdat[4 * x + 3]);
            } else {
                let r = (cdat[8 * x] << 8) | cdat[8 * x + 1];
                let g = (cdat[8 * x + 2] << 8) | cdat[8 * x + 3];
                let b = (cdat[8 * x + 4] << 8) | cdat[8 * x + 5];
                let a = (cdat[8 * x + 6] << 8) | cdat[8 * x + 7];
                putNRGBA64(ref img, px, py, r, g, b, a);
            }
            x += 1;
        }
        let t = pdat;
        pdat = cdat;
        cdat = t;
        y += 1;
    }
    rp
}

fn abs8(int d) : int { if d < 128 { d } else { 256 - d } }

// filterRow chooses and applies the filter for row cr[0] (Go's filter):
// it returns the filter type; the filtered rows are in cr[1..4].
fn filterRow(ref List<List<int>> cr, view List<int> pr, int bpp) : int {
    let n = cr[0].len();
    var sum = 0;
    var i = 0;
    // up
    while i < n {
        cr[2][i] = (cr[0][i] - pr[i]) & 255;
        sum += abs8(cr[2][i]);
        i += 1;
    }
    var best = sum;
    var filter = 2;
    // Paeth
    sum = 0;
    i = 0;
    while i < bpp {
        cr[4][i] = (cr[0][i] - pr[i]) & 255;
        sum += abs8(cr[4][i]);
        i += 1;
    }
    while i < n {
        cr[4][i] = (cr[0][i] - paeth(cr[0][i - bpp], pr[i], pr[i - bpp])) & 255;
        sum += abs8(cr[4][i]);
        if sum >= best { break; }
        i += 1;
    }
    if sum < best {
        best = sum;
        filter = 4;
    }
    // none
    sum = 0;
    i = 0;
    while i < n {
        sum += abs8(cr[0][i]);
        if sum >= best { break; }
        i += 1;
    }
    if sum < best {
        best = sum;
        filter = 0;
    }
    // sub
    sum = 0;
    i = 0;
    while i < bpp {
        cr[1][i] = cr[0][i];
        sum += abs8(cr[1][i]);
        i += 1;
    }
    while i < n {
        cr[1][i] = (cr[0][i] - cr[0][i - bpp]) & 255;
        sum += abs8(cr[1][i]);
        if sum >= best { break; }
        i += 1;
    }
    if sum < best {
        best = sum;
        filter = 1;
    }
    // average
    sum = 0;
    i = 0;
    while i < bpp {
        cr[3][i] = (cr[0][i] - pr[i] / 2) & 255;
        sum += abs8(cr[3][i]);
        i += 1;
    }
    while i < n {
        cr[3][i] = (cr[0][i] - (cr[0][i - bpp] + pr[i]) / 2) & 255;
        sum += abs8(cr[3][i]);
        if sum >= best { break; }
        i += 1;
    }
    if sum < best { filter = 3; }
    filter
}

fn writeChunk(ref List<u8> out, view List<int> tab, view List<u8> b, view str name) {
    let n = b.len();
    for x in [(n >> 24) & 255, (n >> 16) & 255, (n >> 8) & 255, n & 255] { ref out.push(u8(x)); }
    let start = out.len();
    var i = 0;
    while i < 4 {
        ref out.push(name.byteAt(i));
        i += 1;
    }
    for x in b { ref out.push(x); }
    let crc = crc32(tab, 0, out, start, out.len());
    for x in [(crc >> 24) & 255, (crc >> 16) & 255, (crc >> 8) & 255, crc & 255] { ref out.push(u8(x)); }
}

// encode writes img as Go's png.Encoder{CompressionLevel: level} writes an
// *image.RGBA (level is a zlib level, 9 for BestCompression).
fn encode(view Image img, int level) : List<u8> {
    let tab = crcTable();
    var out = List<u8>();
    for x in [137, 80, 78, 71, 13, 10, 26, 10] { ref out.push(u8(x)); }
    var opaque = true;
    var i = 3;
    while i < img.pix.len() {
        if img.pix[i] != u8(255) {
            opaque = false;
            break;
        }
        i += 4;
    }
    var ihdr = List<u8>();
    for x in [(img.w >> 24) & 255, (img.w >> 16) & 255, (img.w >> 8) & 255, img.w & 255, (img.h >> 24) & 255, (img.h >> 16) & 255, (img.h >> 8) & 255, img.h & 255] { ref ihdr.push(u8(x)); }
    ref ihdr.push(u8(8));
    ref ihdr.push(u8(if opaque { CT_TRUECOLOR } else { CT_TRUECOLOR_ALPHA }));
    ref ihdr.push(u8(0));
    ref ihdr.push(u8(0));
    ref ihdr.push(u8(0));
    writeChunk(ref out, tab, ihdr, "IHDR");
    let bpp = if opaque { 3 } else { 4 };
    let sz = bpp * img.w;
    var cr = List<List<int>>();
    i = 0;
    while i < 5 {
        ref cr.push(util.ints(sz, 0));
        i += 1;
    }
    var pr = util.ints(sz, 0);
    var z = flate.newZlib(level);
    var y = 0;
    while y < img.h {
        var k = 0;
        var x = 0;
        while x < img.w {
            let o = 4 * (y * img.w + x);
            if opaque {
                cr[0][k] = int(img.pix[o]);
                cr[0][k + 1] = int(img.pix[o + 1]);
                cr[0][k + 2] = int(img.pix[o + 2]);
                k += 3;
            } else {
                let a = int(img.pix[o + 3]);
                if a == 0 {
                    cr[0][k] = 0;
                    cr[0][k + 1] = 0;
                    cr[0][k + 2] = 0;
                    cr[0][k + 3] = 0;
                } else if a == 255 {
                    cr[0][k] = int(img.pix[o]);
                    cr[0][k + 1] = int(img.pix[o + 1]);
                    cr[0][k + 2] = int(img.pix[o + 2]);
                    cr[0][k + 3] = 255;
                } else {
                    let m = 257 * 65535;
                    let aa = a * 257;
                    cr[0][k] = ((int(img.pix[o]) * m / aa) >> 8) & 255;
                    cr[0][k + 1] = ((int(img.pix[o + 1]) * m / aa) >> 8) & 255;
                    cr[0][k + 2] = ((int(img.pix[o + 2]) * m / aa) >> 8) & 255;
                    cr[0][k + 3] = a;
                }
                k += 4;
            }
            x += 1;
        }
        var f = 0;
        if level != 0 { f = filterRow(ref cr, pr, bpp); }
        var row = List<u8>.withCapacity(sz + 1);
        ref row.push(u8(f));
        for v in cr[f] { ref row.push(u8(v)); }
        ref z.write(row);
        let t = pr;
        pr = cr[0];
        cr[0] = t;
        y += 1;
    }
    let comp = ref z.close();
    // the bufio.Writer in front of the IDAT writer: 32 KB chunks
    var off = 0;
    while off < comp.len() {
        var end = off + 32768;
        if end > comp.len() { end = comp.len(); }
        var chunk = List<u8>.withCapacity(end - off);
        i = off;
        while i < end {
            ref chunk.push(comp[i]);
            i += 1;
        }
        writeChunk(ref out, tab, chunk, "IDAT");
        off = end;
    }
    writeChunk(ref out, tab, List<u8>(), "IEND");
    out
}
